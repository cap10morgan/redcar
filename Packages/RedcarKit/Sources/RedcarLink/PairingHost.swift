import Foundation
import Network
import RedcarModel
import Synchronization

/// The Mac's side of pairing: listens for one new device. Keep it running only while the person
/// can see that the Mac takes new devices, because it is the only part of Redcar that talks to
/// strangers.
public final class PairingHost: Sendable {
    /// Each time a code is shown is one guess at it, so there are only a few.
    static let maxAttempts = 5
    /// Strangers can open sockets. Past this many the oldest that is still greeting has to go.
    static let maxGreeting = 8

    private struct State {
        var listening: Listening?
        var isOver = false
        var attempts = 0
        /// The connection whose code is on screen. One at a time, or people would compare the
        /// wrong numbers.
        var showing: UUID?
        /// Connections that haven't got that far, oldest first.
        var greeting: [(id: UUID, connection: NWConnection)] = []
        var tasks: [UUID: Task<Void, Never>] = [:]
    }

    private let identity: DeviceIdentity
    private let trust: TrustStore
    private let info: HostInfo
    private let name: String
    private let timing: Pairing.Timing
    private let reach: @Sendable () -> (port: UInt16, addresses: [String])
    private let confirm: ConfirmCode
    private let queue = DispatchQueue(label: "redcar.pairing.host")
    private let state = Mutex(State())
    private let result = Promise<TrustStore.Device>()

    /// `reach` says where the paired device will find the link itself.
    public convenience init(identity: DeviceIdentity, trust: TrustStore, info: HostInfo, reach: @escaping @Sendable () -> (port: UInt16, addresses: [String]), confirm: @escaping ConfirmCode) {
        self.init(identity: identity, trust: trust, info: info, timing: .init(), reach: reach, confirm: confirm)
    }

    init(identity: DeviceIdentity, trust: TrustStore, info: HostInfo, timing: Pairing.Timing, reach: @escaping @Sendable () -> (port: UInt16, addresses: [String]) = { (LinkPort.link, []) }, confirm: @escaping ConfirmCode) {
        self.identity = identity
        self.trust = trust
        self.info = info
        name = Pairing.displayName(info.name)
        self.timing = timing
        self.reach = reach
        self.confirm = confirm
    }

    /// Returns the port. A `PairingHost` is used once; make a new one for the next device.
    @discardableResult
    public func start() async throws -> UInt16 { try await start(ports: [LinkPort.pairing], advertised: true, loopbackOnly: false) }

    @discardableResult
    func start(ports: [UInt16], advertised: Bool, loopbackOnly: Bool) async throws -> UInt16 {
        let listening = try await Listening.start(
            ports: ports,
            announcement: advertised ? Announcement(type: MacFinder.pairingService, name: info.name, key: identity.fingerprint) : nil,
            loopbackOnly: loopbackOnly,
            queue: queue,
            parameters: { try LinkTLS.parameters(identity: identity, queue: queue) { _ in true } },
            accept: { [weak self] in self?.accept($0) },
            failed: { [weak self] in self?.end(.failure($0)) }
        )
        let isOver = state.withLock { state in
            if !state.isOver { state.listening = listening }
            return state.isOver
        }
        guard !isOver else {
            listening.stop()
            throw CancellationError()
        }
        return listening.port
    }

    /// The device that was paired and saved. Throws `LinkError.tooManyAttempts`, or
    /// `CancellationError` after `stop()`. Nothing listens any more by then.
    public func outcome() async throws -> TrustStore.Device { try await result.value() }

    /// Stops listening and drops whoever is pairing, codes on screen included.
    public func stop() { end(.failure(CancellationError())) }

    private func end(_ outcome: Result<TrustStore.Device, any Error>, keeping winner: UUID? = nil) {
        let (listening, connections, tasks) = state.withLock { state in
            state.isOver = true
            defer {
                state.listening = nil
                state.greeting = []
                state.tasks = [:]
            }
            return (state.listening, state.greeting.map(\.connection), state.tasks.filter { $0.key != winner }.map(\.value))
        }
        listening?.stop()
        for connection in connections { connection.forceCancel() }
        for task in tasks { task.cancel() }
        result.finish(outcome)
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let dropped: NWConnection? = state.withLock { state in
            guard !state.isOver else { return connection }
            state.greeting.append((id, connection))
            state.tasks[id] = Task { [weak self] in await self?.serve(connection, id: id) }
            return state.greeting.count > Self.maxGreeting ? state.greeting.removeFirst().connection : nil
        }
        dropped?.forceCancel()
    }

    private func serve(_ connection: NWConnection, id: UUID) async {
        defer {
            let isSpent = state.withLock { state in
                state.greeting.removeAll { $0.id == id }
                state.tasks[id] = nil
                if state.showing == id { state.showing = nil }
                return !state.isOver && state.attempts >= Self.maxAttempts && state.showing == nil
            }
            if isSpent { end(.failure(LinkError.tooManyAttempts)) }
        }
        // Saying nothing gets a stranger nowhere: greetings go on side by side, end soon, and
        // don't count as an attempt.
        guard let channel = try? await LinkChannel.open(connection, on: DispatchQueue(label: "redcar.pairing.host.connection"), maxFrame: Pairing.maxFrame, timeout: timing.greeting) else { return }
        defer { channel.finish() }
        guard let (code, deviceName) = try? await withDeadline(timing.greeting, { [self] in try await greet(channel, id: id) }) else { return }
        guard let device = try? await withDeadline(timing.comparing, { [self] in try await compare(code, deviceName, over: channel) }) else { return }
        end(.success(device), keeping: id)
    }

    /// Everything up to the point where the code can be shown.
    private func greet(_ channel: LinkChannel, id: UUID) async throws -> (code: String, deviceName: String) {
        let me = identity.fingerprint
        guard case .hello(let version, let deviceName) = try await channel.receivePairing() else { throw LinkError.badMessage }
        var refusal: Pairing.Refusal?
        if version != Pairing.version { refusal = version < Pairing.version ? .deviceOutdated : .hostOutdated }
        if channel.peer == me { refusal = .sameDevice }
        if state.withLock({ $0.showing != nil }) { refusal = .busy }
        if let refusal {
            try await channel.send(.refused(refusal))
            throw LinkError.busy
        }
        let nonce = Pairing.newNonce()
        try await channel.send(.offer(name: name, commitment: Pairing.commitment(host: me, device: channel.peer, hostNonce: nonce)))
        guard case .nonce(let deviceNonce) = try await channel.receivePairing(), deviceNonce.count == Pairing.nonceSize else { throw LinkError.badMessage }
        // From here the device can work out the code, so from here it counts.
        let isOurTurn = state.withLock { state in
            guard !state.isOver, state.showing == nil, state.attempts < Self.maxAttempts else { return false }
            state.showing = id
            state.attempts += 1
            state.greeting.removeAll { $0.id == id }
            return true
        }
        guard isOurTurn else {
            try await channel.send(.refused(.busy))
            throw LinkError.busy
        }
        try await channel.send(.nonce(nonce))
        return (Pairing.code(host: me, device: channel.peer, hostNonce: nonce, deviceNonce: deviceNonce, hostName: name, deviceName: deviceName), deviceName)
    }

    /// Returns once both people said yes and the device is saved.
    private func compare(_ code: String, _ deviceName: String, over channel: LinkChannel) async throws -> TrustStore.Device {
        let device = TrustStore.Device(key: channel.peer, name: Pairing.displayName(deviceName))
        let theySaidYes = Promise<Void>()
        let isSaved = Mutex(false)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { [self] in
                    let isMatch = await confirm(code, device.name)
                    try Task.checkCancellation()
                    try await channel.send(.answer(isMatch))
                    guard isMatch else { throw LinkError.declinedHere }
                    try await theySaidYes.value()
                    // Saved before the device hears of it, so that it can connect right away.
                    let mayStillSave = state.withLock { !$0.isOver }
                    guard mayStillSave else { throw CancellationError() }
                    trust.allow(device)
                    isSaved.withLock { $0 = true }
                    let (port, addresses) = reach()
                    try await channel.send(.done(appVersion: info.appVersion, port: port, addresses: addresses))
                    // Closing now could overtake the message. The device hangs up when it has it.
                    try await Task.sleep(for: .seconds(3))
                }
                group.addTask {
                    guard case .answer(true) = try await channel.receivePairing() else { throw LinkError.declinedThere }
                    theySaidYes.finish(.success(()))
                    // Nothing more should come. This is how a device that gives up now, or
                    // vanishes, takes its question off the Mac's screen.
                    _ = try await channel.receivePairing()
                    throw LinkError.badMessage
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        } catch {
            guard isSaved.withLock({ $0 }) else { throw error }
        }
        return device
    }
}
