import Foundation
import Network
@testable import RedcarLink
import RedcarModel
import Synchronization
import Testing

/// Waits for something that happens elsewhere. Generous, because build machines get busy.
func eventually(_ what: Comment, within limit: Duration = .seconds(20), sourceLocation: SourceLocation = #_sourceLocation, _ test: () async -> Bool) async {
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
        if await test() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Never happened: \(what)", sourceLocation: sourceLocation)
}

func failure<T>(_ work: () async throws -> T) async -> LinkError? {
    do { _ = try await work(); return nil } catch { return LinkError(error) }
}

final class Log<T: Sendable>: Sendable {
    private let items = Mutex<[T]>([])
    func add(_ item: T) { items.withLock { $0.append(item) } }
    var all: [T] { items.withLock { $0 } }
}

func local(_ port: UInt16) -> NWEndpoint { MacAddress(host: "127.0.0.1", port: port).endpoint(defaultPort: port) }

/// A host with a server on a free loopback port.
final class TestHost: Sendable {
    let identity = DeviceIdentity()
    let trust = TrustStore(file: nil)
    let server: LinkServer
    /// The device names that were given a `HostClient`.
    let served = Log<String>()
    let port = Mutex<UInt16>(0)

    init(_ client: any HostClient = DemoHost(), identity: DeviceIdentity? = nil, trust: TrustStore? = nil, limits: LinkServer.Limits = .init(), version: Version = .init()) {
        let served = served
        server = LinkServer(
            identity: identity ?? self.identity, trust: trust ?? self.trust, info: HostInfo(id: UUID(), name: "Studio", appVersion: "1.0"),
            limits: limits, version: version
        ) { device in
            served.add(device.name)
            return client
        }
    }

    deinit { server.stop() }

    @discardableResult
    func start(on wanted: UInt16? = nil) async throws -> Self {
        let got = try await server.start(ports: wanted.map { [$0] } ?? [], advertised: false, loopbackOnly: true)
        port.withLock { $0 = got }
        return self
    }

    var endpoint: NWEndpoint { local(port.withLock { $0 }) }

    func newDevice(_ name: String = "Phone") -> DeviceIdentity {
        let device = DeviceIdentity()
        trust.allow(.init(key: device.fingerprint, name: name))
        return device
    }

    func remote(_ device: DeviceIdentity, via endpoint: NWEndpoint? = nil, timing: RemoteHost.Timing = .fast, version: Version = .init()) async -> RemoteHost {
        let route = endpoint ?? self.endpoint
        let remote = RemoteHost(identity: device, key: identity.fingerprint, name: "Studio", timing: timing, version: version, routes: { [route] })
        await remote.start()
        return remote
    }

    /// A device that speaks the protocol by hand and can break its rules.
    func raw(_ device: DeviceIdentity, via proxy: NWEndpoint? = nil, begins: Bool = true) async throws -> LinkChannel {
        let queue = DispatchQueue(label: "test.raw")
        let key = identity.fingerprint
        let parameters = try LinkTLS.parameters(identity: device, queue: queue) { $0 == key }
        let channel = try await LinkChannel.open(NWConnection(to: proxy ?? endpoint, using: parameters), on: queue, timeout: .seconds(10))
        guard begins else { return channel }
        _ = try Wire.decode(Welcome.self, from: await channel.receive())
        try await channel.send(Wire.encode(Version()))
        return channel
    }
}

extension RemoteHost.Timing {
    static let fast = Self(connect: .seconds(10), stagger: .milliseconds(20), firstRetry: .milliseconds(20), lastRetry: .milliseconds(200), hopelessRetry: .seconds(30), grace: .seconds(8), ping: .seconds(1), silence: .seconds(10), probe: .seconds(4))
}

extension LinkChannel {
    func send(_ message: DeviceMessage) async throws { try await send(Wire.encode(message)) }

    /// Skips updates and returns the answer to `id`.
    func answer(to id: UUID) async throws -> HostMessage {
        try await withDeadline(.seconds(20)) { [self] in
            while true {
                let message = try Wire.decode(HostMessage.self, from: await receive())
                switch message {
                case .result(id, _), .failure(id, _): return message
                default: continue
                }
            }
        }
    }
}

/// The demo, with a count of what was carried out and a way to hold `writeSummaryNow` back.
actor CountingHost: HostClient {
    let demo = DemoHost()
    private(set) var performed: [HostCommand] = []
    private(set) var cancelled = 0
    private let gate = Promise<Void>()

    func updates() async -> AsyncStream<HostUpdate> { await demo.updates() }

    func perform(_ command: HostCommand) async throws -> HostResult {
        performed.append(command)
        if command == .writeSummaryNow {
            do { try await gate.value() } catch {
                cancelled += 1
                throw error
            }
        }
        return try await demo.perform(command)
    }

    func open() { gate.finish(.success(())) }
}

/// What a device sees, kept up to date like the app does.
final class Viewer: Sendable {
    private struct Seen { var state: HostState?; var states = 0; var isOver = false }
    private let seen = Mutex(Seen())
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(_ client: any HostClient) {
        let following = Task { [weak self] in
            for await update in await client.updates() { self?.receive(update) }
            self?.seen.withLock { $0.isOver = true }
        }
        task.withLock { $0 = following }
    }

    deinit { task.withLock { $0 }?.cancel() }

    private func receive(_ update: HostUpdate) {
        seen.withLock { seen in
            if case .state(let new) = update {
                seen.state = new
                seen.states += 1
            } else { seen.state?.apply(update) }
        }
    }

    var state: HostState? { seen.withLock(\.state) }
    /// How many whole states arrived.
    var states: Int { seen.withLock(\.states) }
    var isOver: Bool { seen.withLock(\.isOver) }
    func title(_ id: Agent.ID) -> String? { state?.agents.first { $0.id == id }?.title }
}

/// Passes bytes on to a server until told to cut them off or to swallow them, like a network
/// that goes away with and without saying so.
final class Proxy: Sendable {
    private let target: NWEndpoint
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.proxy")
    private let connections = Mutex<[NWConnection]>([])
    private let isSwallowing = Mutex(false)
    /// Before each piece of up to 64 KB is passed on.
    private let delay: DispatchTimeInterval?

    init(to target: NWEndpoint, delay: DispatchTimeInterval? = nil) throws {
        self.target = target
        self.delay = delay
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
    }

    deinit { stop() }

    func start() async throws -> NWEndpoint {
        let ready = Promise<UInt16>()
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak listener] in if case .ready = $0 { ready.finish(.success(listener?.port?.rawValue ?? 0)) } }
        listener.start(queue: queue)
        return local(try await ready.value())
    }

    private func accept(_ near: NWConnection) {
        let far = NWConnection(to: target, using: .tcp)
        connections.withLock { $0 += [near, far] }
        near.start(queue: queue)
        far.start(queue: queue)
        pump(near, far)
        pump(far, near)
    }

    private func pump(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isDone, error in
            guard let self else { return }
            if let data, !self.isSwallowing.withLock({ $0 }) { to.send(content: data, completion: .idempotent) }
            if isDone || error != nil { return to.cancel() }
            if let delay { queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.pump(from, to) } } else { pump(from, to) }
        }
    }

    func cut() {
        for connection in connections.withLock({ all in defer { all = [] }; return all }) { connection.forceCancel() }
    }

    func swallow(_ on: Bool) { isSwallowing.withLock { $0 = on } }

    func stop() {
        listener.cancel()
        cut()
    }
}
