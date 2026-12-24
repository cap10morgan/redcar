import Foundation
import Network
import RedcarModel
import Synchronization

/// A paired Mac on the other end of the link. It keeps trying to stay connected until `stop()`.
public actor RemoteHost: HostClient {
    public enum Connection: Equatable, Sendable {
        case connecting
        case connected
        /// Trying again by itself. Why it isn't connected, ready to show.
        case lost(String)
        /// The Mac turned this device away; only pairing again helps. Ready to show.
        case notAllowed(String)
    }

    /// What the Mac says about itself on every connection.
    struct Greeting: Equatable, Sendable {
        var name: String
        var addresses: [String]
        var port: UInt16
    }

    struct Timing: Sendable {
        var connect = Duration.seconds(10)
        /// Head start of each route over the next, best first.
        var stagger = Duration.milliseconds(300)
        var firstRetry = Duration.milliseconds(500)
        var lastRetry = Duration.seconds(15)
        /// Between tries when only a person can fix it.
        var hopelessRetry = Duration.seconds(60)
        /// How long a command waits for the connection to come back.
        var grace = Duration.seconds(8)
        var ping = Duration.seconds(10)
        var silence = Duration.seconds(25)
        /// How long an answer to a ping may take when the network has just changed.
        var probe = Duration.seconds(4)
    }

    /// Stands for the Mac everywhere in the app. Made from its key.
    public nonisolated let id: UUID

    private let identity: DeviceIdentity
    private let key: Fingerprint
    private var name: String
    private let routes: @Sendable () async -> [NWEndpoint]
    private let onGreeting: @Sendable (Greeting) -> Void
    private let timing: Timing
    private let version: Version

    private struct Session {
        var id: UUID
        var channel: LinkChannel
        /// The host's memory of commands it carried out. See `Welcome.run`.
        var run: UUID
        var outgoing: AsyncStream<Data>.Continuation
    }

    private struct Pending {
        var order: Int
        var frame: Data
        var isRepeatable: Bool
        /// The host that may have carried it out already.
        var sentTo: UUID?
        var sends = 0
        /// Someone wants to know what became of it, however long that takes.
        var isPatient = false
        let answer = Promise<HostResult>()
    }

    private var loop: Task<Void, Never>?
    private var isStopped = false
    private var isSuspended = false
    private var session: Session?
    private var pending: [UUID: Pending] = [:]
    private var commandCount = 0
    /// Counts lost connections, so that each one gives its commands the full time to recover.
    private var outage = 0
    /// Set while the last try ended in a way that waiting won't fix.
    private var hopeless: LinkError?
    private var latest: HostState?
    /// The conversations that are open, and who is loading them.
    private var transcripts: [Agent.ID: TranscriptCopy] = [:]
    private var loads: [Agent.ID: (id: UUID, task: Task<[TranscriptItem], any Error>)] = [:]
    private var viewers: [UUID: AsyncStream<HostUpdate>.Continuation] = [:]
    private var watchers: [UUID: AsyncStream<Connection>.Continuation] = [:]
    private var pause: Promise<Void>?
    private var skipsNextPause = false
    public private(set) var connection = Connection.connecting

    /// Looks for the Mac on the local network and at every address known for it. Whatever answers
    /// there still has to prove that it holds the pinned key.
    public init(identity: DeviceIdentity, mac: TrustStore.Mac, trust: TrustStore, finder: MacFinder) {
        let id = mac.id
        self.init(identity: identity, key: mac.key, name: mac.name, routes: {
            finder.linkEndpoints(of: id) + (trust.mac(id)?.places.map { $0.endpoint(defaultPort: LinkPort.link) } ?? [])
        }, onGreeting: { greeting in
            trust.updateMac(id) { mac in
                mac.name = greeting.name
                mac.knownAddresses = greeting.addresses
                mac.port = greeting.port
                mac.lastSeen = .now
            }
        })
    }

    init(
        identity: DeviceIdentity, key: Fingerprint, name: String, timing: Timing = Timing(), version: Version = Version(),
        routes: @escaping @Sendable () async -> [NWEndpoint], onGreeting: @escaping @Sendable (Greeting) -> Void = { _ in }
    ) {
        id = key.id
        self.identity = identity
        self.key = key
        self.name = name
        self.timing = timing
        self.version = version
        self.routes = routes
        self.onGreeting = onGreeting
    }

    // MARK: Life

    public func start() {
        guard loop == nil, !isStopped else { return }
        loop = Task { await run() }
    }

    /// Ends it for good: the streams finish and open commands fail.
    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        loop?.cancel()
        session?.channel.close()
        pause?.finish(.success(()))
        failAll("\(name) was removed from this device.")
        for viewer in viewers.values { viewer.finish() }
        for watcher in watchers.values { watcher.finish() }
    }

    /// Something changed that may help: the network, the app coming back, the Mac showing up.
    /// Tries again now, or makes sure that a connection that looks fine still is.
    public func nudge() async {
        guard let session else {
            skipsNextPause = true
            pause?.finish(.success(()))
            return
        }
        let asked = ContinuousClock.now
        session.outgoing.yield(Self.ping)
        try? await Task.sleep(for: timing.probe)
        if session.channel.lastHeard < asked { session.channel.close() }
    }

    /// The app goes to the background, where iOS cuts connections without telling anyone. Lets
    /// open commands finish first, for a moment.
    public func suspend() async {
        isSuspended = true
        let deadline = ContinuousClock.now + .seconds(4)
        while isSuspended, session != nil, !pending.isEmpty, .now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        if isSuspended { session?.channel.close() }
    }

    public func resume() async {
        isSuspended = false
        await nudge()
    }

    // MARK: HostClient

    public func updates() -> AsyncStream<HostUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: HostUpdate.self)
        guard !isStopped else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        // Only a live state: viewers take one to mean that the Mac is connected.
        if connection == .connected, let latest { continuation.yield(.state(latest)) }
        viewers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.dropViewer(id) } }
        return stream
    }

    /// Starts with the current state of the connection.
    public func connections() -> AsyncStream<Connection> {
        let (stream, continuation) = AsyncStream.makeStream(of: Connection.self)
        continuation.yield(connection)
        guard !isStopped else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.dropWatcher(id) } }
        return stream
    }

    private func dropViewer(_ id: UUID) { viewers[id] = nil }
    private func dropWatcher(_ id: UUID) { watchers[id] = nil }

    /// Always returns: with the answer, with an error in words, or because the caller was cancelled.
    public func perform(_ command: HostCommand) async throws -> HostResult {
        switch command {
        case .openTranscript(let id): return .transcript(try await transcript(id))
        case .closeTranscript(let id):
            transcripts[id] = nil
            loads.removeValue(forKey: id)?.task.cancel()
        default: break
        }
        return try await send(command)
    }

    /// Brings a conversation here piece by piece, so that answers and news get through in between. Viewers see
    /// the newest part at once, as an update. Whoever asks while it is under way gets the same, with what is new.
    private func transcript(_ id: Agent.ID) async throws -> [TranscriptItem] {
        transcripts[id, default: .init()].mayBeBehind()
        if let load = loads[id] { return try await load.task.value }
        let load = UUID()
        let task = Task {
            defer { if loads[id]?.id == load { loads[id] = nil } }
            while let step = transcripts[id]?.next {
                guard case .transcriptPart(let part) = try await send(.loadTranscriptPart(id, since: step.since, before: step.before)) else { throw LinkError.badMessage }
                // Closed meanwhile, and perhaps opened again by someone else.
                try Task.checkCancellation()
                let news = transcripts[id]?.take(part, for: step) ?? []
                if !news.isEmpty { for viewer in viewers.values { viewer.yield(.transcript(id, news)) } }
            }
            return transcripts[id]?.items ?? []
        }
        loads[id] = (load, task)
        return try await task.value
    }

    private func send(_ command: HostCommand) async throws -> HostResult {
        // Refused before it leaves: a sign-in token has no business on the network.
        guard !command.isForHostOnly else { throw HostError("Only \(name) itself can change this.") }
        guard !isStopped else { throw HostError("\(name) was removed from this device.") }
        if let hopeless { throw HostError(hopeless.words(for: name)) }
        try Task.checkCancellation()
        let id = UUID()
        let frame = try Wire.encode(DeviceMessage.command(id, command))
        guard frame.count <= LinkChannel.maxFrame else { throw HostError(LinkError.frameTooLarge.words(for: name)) }
        commandCount += 1
        let command = Pending(order: commandCount, frame: frame, isRepeatable: command.isRepeatable)
        pending[id] = command
        defer { pending[id] = nil }
        if session == nil { giveUpLater(on: id) } else { transmit(id) }
        do { return try await command.answer.value() } catch {
            if error is CancellationError, let cancel = try? Wire.encode(DeviceMessage.cancel(id)) { session?.outgoing.yield(cancel) }
            throw error
        }
    }

    /// Sends a command that was given up on once more, under its old id: if the host has carried it out already,
    /// it just answers again.
    private func ask(about id: UUID, _ old: Pending) async throws -> HostResult {
        guard !isStopped else { throw unconfirmed(id, old, "\(name) was removed from this device.") }
        let command = Pending(order: old.order, frame: old.frame, isRepeatable: false, sentTo: old.sentTo, isPatient: true)
        pending[id] = command
        defer { pending[id] = nil }
        if let session { session.run == command.sentTo ? transmit(id) : giveUp(on: id) }
        return try await command.answer.value()
    }

    private func unconfirmed(_ id: UUID, _ command: Pending, _ reason: String) -> UnconfirmedError {
        UnconfirmedError("\(reason) Check whether this went through before you try again.") { [self] in try await ask(about: id, command) }
    }

    private func transmit(_ id: UUID) {
        guard let session, let frame = pending[id]?.frame else { return }
        pending[id]?.sentTo = session.run
        pending[id]?.sends += 1
        session.outgoing.yield(frame)
    }

    /// The connection may be back in a moment, for example after a change of network. If it
    /// isn't, say what is known about the command.
    private func giveUpLater(on id: UUID) {
        Task { [timing, outage] in
            try? await Task.sleep(for: timing.grace)
            if session == nil, outage == self.outage, pending[id]?.isPatient == false { giveUp(on: id) }
        }
    }

    private func giveUp(on id: UUID) {
        guard let command = pending.removeValue(forKey: id) else { return }
        command.answer.finish(.failure(command.sentTo == nil || command.isRepeatable
            ? HostError("Not connected to \(name). Try again when it is back.")
            : unconfirmed(id, command, "The connection to \(name) was lost before it answered.")))
    }

    private func failAll(_ words: String) {
        for (id, command) in pending {
            command.answer.finish(.failure(command.sentTo == nil || command.isRepeatable ? HostError(words) : unconfirmed(id, command, words)))
        }
        pending = [:]
    }

    // MARK: Connecting

    private func run() async {
        var delay = timing.firstRetry
        while !Task.isCancelled {
            if isSuspended {
                publish(.connecting)
                await rest(nil)
                continue
            }
            var problem = LinkError.closed
            var connectedAt: ContinuousClock.Instant?
            do {
                let (channel, welcome) = try await connect()
                connectedAt = .now
                try await converse(over: channel, welcome: welcome)
            } catch { problem = LinkError(error) }
            guard !Task.isCancelled else { return }
            if isSuspended { continue }
            hopeless = nil
            switch problem {
            case .notAllowed, .outdated, .identity:
                hopeless = problem
                failAll(problem.words(for: name))
                publish(problem == .notAllowed ? .notAllowed(problem.words(for: name)) : .lost(problem.words(for: name)))
                await rest(timing.hopelessRetry)
                delay = timing.firstRetry
            default:
                publish(.lost(problem.words(for: name)))
                // A Mac that lets us in and hangs up right away must not be asked in a tight loop.
                if let connectedAt, connectedAt.duration(to: .now) > .seconds(5) { delay = timing.firstRetry }
                // Spread out, so that several devices don't all come back in the same instant.
                await rest(delay * Double.random(in: 0.8...1.2)) ? (delay = timing.firstRetry) : (delay = min(delay * 2, timing.lastRetry))
            }
        }
    }

    /// Waits for `time`, or until something says it is worth trying. True if something did.
    @discardableResult
    private func rest(_ time: Duration?) async -> Bool {
        if skipsNextPause {
            skipsNextPause = false
            return true
        }
        let pause = Promise<Void>()
        self.pause = pause
        defer {
            self.pause = nil
            skipsNextPause = false
        }
        guard let time else { return (try? await pause.value()) != nil }
        return (try? await withDeadline(time) { try await pause.value() }) != nil
    }

    private func connect() async throws -> (LinkChannel, Welcome) {
        let routes = await routes()
        guard !routes.isEmpty else { throw LinkError.notFound }
        // All routes at once, each with a small head start over the next: nobody can know
        // whether a phone is at home or away, and a dead route may take long to say so.
        return try await withThrowingTaskGroup(of: Result<(LinkChannel, Welcome), LinkError>.self) { group in
            for (i, route) in routes.prefix(8).enumerated() {
                group.addTask { [identity, key, timing, version] in
                    do {
                        try await Task.sleep(for: timing.stagger * i)
                        return .success(try await Self.greet(route, identity: identity, key: key, version: version, timeout: timing.connect))
                    } catch { return .failure(LinkError(error)) }
                }
            }
            var winner: (LinkChannel, Welcome)?
            var worst = LinkError.notFound
            for try await result in group {
                switch result {
                case .success(let link):
                    if winner == nil { winner = link } else { link.0.close() }
                    group.cancelAll()
                case .failure(let error): if error.weight > worst.weight { worst = error }
                }
            }
            guard let winner else { throw worst }
            return winner
        }
    }

    /// Connects over one route and waits until the Mac says that this device is welcome.
    private static func greet(_ route: NWEndpoint, identity: DeviceIdentity, key: Fingerprint, version: Version, timeout: Duration) async throws -> (LinkChannel, Welcome) {
        let queue = DispatchQueue(label: "redcar.link.device")
        let isRightMac = Mutex<Bool?>(nil)
        let parameters = try LinkTLS.parameters(identity: identity, queue: queue) { theirs in
            isRightMac.withLock { $0 = theirs == key }
            return theirs == key
        }
        do {
            let channel = try await LinkChannel.open(NWConnection(to: route, using: parameters), on: queue, timeout: timeout)
            do {
                let first = try await withDeadline(timeout) { try await channel.receive() }
                // Judged first: a newer Mac's welcome may hold things this Redcar can't read.
                let theirs = try Wire.decode(Version.self, from: first)
                if let outdated = LinkProtocol.outdated(theirs: theirs, ours: version) { throw LinkError.outdated(outdated) }
                return (channel, try Wire.decode(Welcome.self, from: first))
            } catch LinkError.outdated(let side) {
                // The Mac says so too, once it knows which version this is.
                try? await channel.send(Wire.encode(version))
                channel.finish()
                throw LinkError.outdated(side)
            } catch {
                channel.close()
                throw error
            }
        } catch {
            switch isRightMac.withLock({ $0 }) {
            case true?: throw error
            case false?: throw LinkError.wrongKey
            // Before the Mac has proved its key anyone on the way could make up a refusal, to
            // get people to pair again while they are listening.
            case nil: throw LinkError(error) == .notAllowed ? LinkError.closed : error
            }
        }
    }

    // MARK: Connected

    private static let ping = (try? Wire.encode(DeviceMessage.ping)) ?? Data()

    /// Returns or throws when the connection ends.
    private func converse(over channel: LinkChannel, welcome: Welcome) async throws {
        defer { channel.close() }
        guard !isStopped, !isSuspended else { return }
        try await channel.send(Wire.encode(version))
        let (outgoing, continuation) = AsyncStream.makeStream(of: Data.self)
        let current = Session(id: UUID(), channel: channel, run: welcome.run, outgoing: continuation)
        session = current
        hopeless = nil
        name = Pairing.displayName(welcome.name)
        onGreeting(Greeting(name: name, addresses: welcome.addresses, port: welcome.port))
        for (id, command) in pending.sorted(by: { $0.value.order < $1.value.order }) {
            // A host that restarted doesn't remember whether it carried this out. And if the
            // connection broke every time, this command may be what breaks it.
            let isForgotten = command.sentTo.map { $0 != welcome.run } ?? false
            if isForgotten && !command.isRepeatable || command.sends >= 3 { giveUp(on: id) } else { transmit(id) }
        }
        defer {
            continuation.finish()
            session = nil
            outage += 1
            for id in pending.keys { giveUpLater(on: id) }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { for await frame in outgoing { try await channel.send(frame) } }
            group.addTask { [self] in
                while true { await receive(try Wire.decode(HostMessage.self, from: await channel.receive())) }
            }
            group.addTask { [timing] in
                while true {
                    try await Task.sleep(for: timing.ping)
                    continuation.yield(Self.ping)
                    if channel.silentSince.duration(to: .now) > timing.silence { throw LinkError.timedOut }
                }
            }
            defer {
                channel.close()
                group.cancelAll()
            }
            try await group.next()
        }
    }

    private func receive(_ message: HostMessage) {
        guard !isStopped else { return }
        switch message {
        case .pong: break
        case .result(let id, let result): pending.removeValue(forKey: id)?.answer.finish(.success(result))
        case .failure(let id, let words): pending.removeValue(forKey: id)?.answer.finish(.failure(HostError(words)))
        case .update(.state(var state)):
            // The rest of the app knows this Mac by its key, not by what it says it is.
            state.host.id = id
            latest = state
            for viewer in viewers.values { viewer.yield(.state(state)) }
            publish(.connected)
        case .update(let update):
            latest?.apply(update)
            for viewer in viewers.values { viewer.yield(update) }
        }
    }

    private func publish(_ new: Connection) {
        guard new != connection, !isStopped else { return }
        connection = new
        for watcher in watchers.values { watcher.yield(new) }
    }
}
