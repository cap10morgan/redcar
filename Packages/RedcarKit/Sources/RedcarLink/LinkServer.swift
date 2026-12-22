import Foundation
import Network
import RedcarModel
import Synchronization

/// Lets paired devices, and nobody else, use this Mac's `HostClient`.
public final class LinkServer: Sendable {
    public enum Event: Sendable {
        /// A device came or went, or was removed.
        case devicesChanged
        /// See `isHidden`.
        case visibilityChanged
        /// The listener stopped working, or works again (nil).
        case problem(String?)
    }

    struct Limits: Sendable {
        /// Strangers can open sockets, so there is a bound on how many they hold and for how long.
        var pendingHandshakes = 32
        var handshake = Duration.seconds(10)
        /// A device pings every 10 seconds. Without this a vanished one would look connected.
        var silence = Duration.seconds(45)
        var openCommands = 64
        var outbox = Outbox.Limits()
    }

    private struct Session {
        var channel: LinkChannel
        var hasBegun = false
    }

    private struct State {
        var listening: Listening?
        /// Changes with every start and stop, so that whatever was under way can tell.
        var generation = 0
        var isRunning = false
        var isHidden = false
        /// Not authenticated yet, oldest first.
        var pending: [(id: UUID, connection: NWConnection)] = []
        var sessions: [UUID: Session] = [:]
        var ledgers: [Fingerprint: CommandLedger] = [:]
        /// Turned away because of its version.
        var outdated: [Fingerprint: LinkError.Outdated] = [:]
        var addresses: [String] = []
    }

    private let identity: DeviceIdentity
    private let trust: TrustStore
    private let info: HostInfo
    private let limits: Limits
    private let version: Version
    private let client: @Sendable (TrustStore.Device) -> any HostClient
    private let onEvent: @Sendable (Event) -> Void
    private let run = UUID()
    private let queue = DispatchQueue(label: "redcar.link.server")
    private let state = Mutex(State())

    /// `client` is asked for a `HostClient` for every connection. See `DeviceClients`.
    public convenience init(
        identity: DeviceIdentity, trust: TrustStore, info: HostInfo,
        onEvent: @escaping @Sendable (Event) -> Void = { _ in },
        client: @escaping @Sendable (TrustStore.Device) -> any HostClient
    ) {
        self.init(identity: identity, trust: trust, info: info, limits: Limits(), version: Version(), onEvent: onEvent, client: client)
    }

    init(
        identity: DeviceIdentity, trust: TrustStore, info: HostInfo, limits: Limits, version: Version = Version(),
        onEvent: @escaping @Sendable (Event) -> Void = { _ in },
        client: @escaping @Sendable (TrustStore.Device) -> any HostClient
    ) {
        self.identity = identity
        self.trust = trust
        self.info = info
        self.limits = limits
        self.version = version
        self.onEvent = onEvent
        self.client = client
    }

    // MARK: Running

    /// Listens on the usual port, or on another one if that is taken. Returns the port.
    @discardableResult
    public func start() async throws -> UInt16 {
        let port = try await start(ports: [LinkPort.link] + (trust.fallbackPort.map { [$0] } ?? []), advertised: true, loopbackOnly: false)
        // Devices that connect by address remember the port, so try to keep it.
        if port != LinkPort.link { trust.setFallbackPort(port) }
        return port
    }

    @discardableResult
    func start(ports: [UInt16], advertised: Bool, loopbackOnly: Bool) async throws -> UInt16 {
        let generation = reset(running: true)
        let listening = try await Listening.start(
            ports: ports,
            announcement: advertised ? Announcement(type: MacFinder.linkService, name: info.name, key: identity.fingerprint) : nil,
            loopbackOnly: loopbackOnly,
            queue: queue,
            parameters: { try LinkTLS.parameters(identity: identity, queue: queue) { [trust] in trust.device($0) != nil } },
            accept: { [weak self] in self?.accept($0) },
            announced: { [weak self] in self?.announced($0, generation) },
            failed: { [weak self] _ in
                self?.restart(generation, ports: ports, advertised: advertised, loopbackOnly: loopbackOnly)
            }
        )
        let isCurrent = state.withLock { state in
            guard state.generation == generation else { return false }
            state.listening = listening
            return true
        }
        guard isCurrent else {
            listening.stop()
            throw CancellationError()
        }
        return listening.port
    }

    private func announced(_ isAnnounced: Bool, _ generation: Int) {
        let isNews = state.withLock { state in
            guard state.generation == generation, state.isHidden == isAnnounced else { return false }
            state.isHidden = !isAnnounced
            return true
        }
        if isNews { onEvent(.visibilityChanged) }
    }

    /// The system can take a listener away, for example when networking restarts.
    private func restart(_ generation: Int, ports: [UInt16], advertised: Bool, loopbackOnly: Bool) {
        guard state.withLock({ $0.generation == generation }) else { return }
        onEvent(.problem("Redcar can’t accept connections right now. It keeps trying."))
        Task { [weak self] in
            var current = generation
            while true {
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.state.withLock({ $0.generation == current }) else { return }
                if (try? await self.start(ports: ports, advertised: advertised, loopbackOnly: loopbackOnly)) != nil {
                    return self.onEvent(.problem(nil))
                }
                // That attempt was a start of its own. Go on only if nobody else stepped in.
                let next = self.state.withLock { $0.generation }
                guard next == current + 1 else { return }
                current = next
            }
        }
    }

    /// Stops listening and ends every connection.
    public func stop() { _ = reset(running: false) }

    /// Returns the new generation.
    private func reset(running: Bool) -> Int {
        let (generation, listening, connections, channels) = state.withLock { state in
            state.generation += 1
            state.isRunning = running
            state.isHidden = false
            state.outdated = [:]
            defer {
                state.listening = nil
                state.pending = []
            }
            return (state.generation, state.listening, state.pending.map(\.connection), state.sessions.values.map(\.channel))
        }
        listening?.stop()
        for connection in connections { connection.forceCancel() }
        for channel in channels { channel.close() }
        return generation
    }

    public var port: UInt16? { state.withLock { $0.listening?.port } }

    /// Whether this Mac listens but can't tell the network, because the system doesn't allow it or
    /// hasn't been answered yet. Devices that know an address can still connect.
    public var isHidden: Bool { state.withLock(\.isHidden) }

    /// Names and addresses that work from other networks. Devices learn them when they connect.
    public func setAddresses(_ addresses: [String]) { state.withLock { $0.addresses = addresses } }

    // MARK: Devices

    public var connectedDevices: Set<UUID> {
        state.withLock { state in Set(state.sessions.values.filter(\.hasBegun).map(\.channel.peer.id)) }
    }

    /// Which side has to update before the two can talk, for every device that came and couldn't. Ready to show.
    public var outdated: String? {
        let outdated = state.withLock(\.outdated)
        let words = trust.devices.compactMap { device in outdated[device.key].map { LinkError.outdated($0).words(for: device.name) } }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// Remembers whether the device's version fits, and tells if that is news.
    private func fits(_ device: Fingerprint, _ outdated: LinkError.Outdated?) -> Bool {
        let before = state.withLock { state in
            defer { state.outdated[device] = outdated }
            return state.outdated[device]
        }
        if before != outdated { onEvent(.devicesChanged) }
        return outdated == nil
    }

    /// Refuses the device from now on, ends its connections and stops what it started.
    public func remove(_ id: UUID) {
        guard let device = trust.devices.first(where: { $0.id == id }) else { return }
        trust.disallow(device.key)
        let (channels, ledger) = state.withLock { state in
            let gone = state.sessions.filter { $0.value.channel.peer == device.key }
            for id in gone.keys { state.sessions[id] = nil }
            state.outdated[device.key] = nil
            return (gone.values.map(\.channel), state.ledgers.removeValue(forKey: device.key))
        }
        ledger?.close()
        for channel in channels { channel.close() }
        onEvent(.devicesChanged)
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let dropped: NWConnection? = state.withLock { state in
            guard state.isRunning else { return connection }
            state.pending.append((id, connection))
            // The oldest has had the most time to prove itself; a real device needs a moment only.
            return state.pending.count > limits.pendingHandshakes ? state.pending.removeFirst().connection : nil
        }
        dropped?.forceCancel()
        guard dropped !== connection else { return }
        Task { await serve(connection, id: id) }
    }

    private func serve(_ connection: NWConnection, id: UUID) async {
        let channel = try? await LinkChannel.open(connection, on: DispatchQueue(label: "redcar.link.server.connection"), timeout: limits.handshake)
        // Trust is checked again in the step that makes the connection visible to `remove`, so a
        // device removed during its handshake can't slip in between.
        let admitted: (TrustStore.Device, CommandLedger, [String], UInt16)? = state.withLock { state in
            state.pending.removeAll { $0.id == id }
            guard let channel, state.isRunning, let device = trust.device(channel.peer) else { return nil }
            state.sessions[id] = Session(channel: channel)
            let ledger = state.ledgers[device.key] ?? CommandLedger()
            state.ledgers[device.key] = ledger
            return (device, ledger, state.addresses, state.listening?.port ?? LinkPort.link)
        }
        guard let channel else { return }
        guard let (device, ledger, addresses, port) = admitted else { return channel.close() }
        defer {
            channel.close()
            let had = state.withLock { $0.sessions.removeValue(forKey: id) }
            if had?.hasBegun == true {
                trust.saw(device.key)
                onEvent(.devicesChanged)
            }
        }
        do {
            // In TLS 1.3 the device thinks it is connected before its key has been judged, so it
            // waits for this.
            try await channel.send(Wire.encode(Welcome(version: version.version, oldest: version.oldest, run: run, name: info.name, appVersion: info.appVersion, addresses: addresses, port: port)))
            let begin = try await withDeadline(limits.handshake) { try Wire.decode(Version.self, from: await channel.receive()) }
            guard fits(device.key, LinkProtocol.outdated(theirs: begin, ours: version)) else { return }
        } catch { return }
        // A device that comes back over another network leaves a dead connection behind.
        let old = state.withLock { state in
            guard state.sessions[id] != nil else { return [LinkChannel]() }
            let old = state.sessions.filter { $0.key != id && $0.value.hasBegun && $0.value.channel.peer == device.key }
            state.sessions[id]?.hasBegun = true
            return old.values.map(\.channel)
        }
        for channel in old { channel.close() }
        trust.saw(device.key)
        onEvent(.devicesChanged)
        await ServerSession(channel: channel, client: client(device), ledger: ledger, hostName: info.name, limits: limits).run()
    }
}
