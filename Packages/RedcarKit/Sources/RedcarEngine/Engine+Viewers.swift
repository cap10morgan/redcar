#if os(macOS)
import Foundation
import RedcarModel

extension Engine {
    /// A connection for one viewer. `deviceName` is nil for this Mac's own window; anyone else is
    /// refused what only the Mac may do, and what they do is recorded under that name.
    public func client(deviceName: String?) -> some HostClient { EngineClient(engine: self, deviceName: deviceName) }
}

/// One viewer: a window on this Mac, or a paired device.
@MainActor
final class EngineClient: HostClient {
    let engine: Engine
    let deviceName: String?
    /// Conversations this viewer has on screen.
    var openTranscripts: Set<Agent.ID> = []
    /// What this viewer was last shown about each agent's branch: all that a push or commit from here may do.
    var shownPlans: [Agent.ID: ShipPlan] = [:]

    func shownPlan(_ id: Agent.ID) throws -> ShipPlan {
        guard let plan = shownPlans[id] else { throw HostError("Look at what would be sent first. Close this and open it again.") }
        return plan
    }

    init(engine: Engine, deviceName: String?) {
        self.engine = engine
        self.deviceName = deviceName
    }

    var requester: Requester { .person(device: deviceName) }

    func updates() async -> AsyncStream<HostUpdate> {
        let id = UUID()
        let feed = Feed(viewer: self) { [engine] in engine.state }
        guard !engine.isShuttingDown else { return AsyncStream { $0.finish() } }
        engine.feeds[id] = feed
        // The stream may be cancelled, or just dropped between two updates. Both end here.
        let lease = Lease { [weak self] in
            Task { @MainActor in self?.drop(id) }
        }
        return AsyncStream(unfolding: {
            defer { withExtendedLifetime(lease) {} }
            return await feed.next()
        }, onCancel: {
            Task { @MainActor in feed.close() }
        })
    }

    private func drop(_ id: UUID) {
        engine.feeds.removeValue(forKey: id)?.close()
        guard !engine.feeds.values.contains(where: { $0.viewer === self }) else { return }
        let closed = openTranscripts
        openTranscripts = []
        closed.forEach(engine.releaseTranscript)
    }

    func perform(_ command: HostCommand) async throws -> HostResult {
        guard deviceName == nil || !command.isForHostOnly else {
            throw HostError("That can only be changed on \(engine.state.host.name) itself.")
        }
        guard !engine.isShuttingDown else { throw HostError("Redcar is quitting on \(engine.state.host.name).") }
        return try await engine.perform(command, for: self)
    }
}

private final class Lease: Sendable {
    private let end: @Sendable () -> Void
    init(_ end: @escaping @Sendable () -> Void) { self.end = end }
    deinit { end() }
}

/// What one viewer has yet to be told. The viewer takes updates when it is ready for them; until
/// then, news about the same thing replaces older news, and if too much piles up it is all dropped
/// for one fresh `.state`. So a slow phone costs little and holds up nobody.
@MainActor
final class Feed {
    let viewer: EngineClient
    private let snapshot: () -> HostState

    private enum Topic: Hashable {
        case agent(Agent.ID), trigger(Trigger.ID), activity(UUID), summary(UUID), transcript(Agent.ID), services, projects, settings
    }

    private var needsState = true
    private var order: [Topic] = []
    private var news: [Topic: HostUpdate] = [:]
    private var waiting: CheckedContinuation<HostUpdate?, Never>?
    private var isClosed = false
    static let limit = 300

    init(viewer: EngineClient, snapshot: @escaping () -> HostState) {
        self.viewer = viewer
        self.snapshot = snapshot
    }

    var pendingCount: Int { order.count }

    func push(_ update: HostUpdate) {
        guard !isClosed else { return }
        let topic = topic(of: update)
        if topic == nil {
            needsState = true
            forgetAllButTranscripts()
        } else if let topic, case .transcript = topic {
            add(update, topic)
        } else if let topic, !needsState {
            if case .agentRemoved(let id) = update { forget(.transcript(id)) }
            add(update, topic)
            if order.count > Self.limit {
                needsState = true
                forgetAllButTranscripts()
            }
        }
        if let waiting, let next = take() {
            self.waiting = nil
            waiting.resume(returning: next)
        }
    }

    func next() async -> HostUpdate? {
        if isClosed { return nil }
        if let next = take() { return next }
        return await withCheckedContinuation { continuation in
            waiting?.resume(returning: nil)
            waiting = continuation
        }
    }

    func close() {
        isClosed = true
        order = []
        news = [:]
        waiting?.resume(returning: nil)
        waiting = nil
    }

    private func take() -> HostUpdate? {
        if needsState {
            needsState = false
            return .state(snapshot())
        }
        guard !order.isEmpty else { return nil }
        return news.removeValue(forKey: order.removeFirst())
    }

    private func add(_ update: HostUpdate, _ topic: Topic) {
        if case .transcript(let id, let new) = update, case .transcript(_, let old)? = news[topic] {
            news[topic] = .transcript(id, Self.merge(old, new))
            return
        }
        if news.updateValue(update, forKey: topic) == nil { order.append(topic) }
    }

    private static func merge(_ old: [TranscriptItem], _ new: [TranscriptItem]) -> [TranscriptItem] {
        var merged = old
        for item in new {
            if let i = merged.lastIndex(where: { $0.id == item.id }) { merged[i] = item } else { merged.append(item) }
        }
        return merged
    }

    private func forget(_ topic: Topic) {
        if news.removeValue(forKey: topic) != nil { order.removeAll { $0 == topic } }
    }

    private func forgetAllButTranscripts() {
        for topic in order {
            if case .transcript = topic { continue }
            news[topic] = nil
        }
        order.removeAll { news[$0] == nil }
    }

    /// Nil for a whole new state.
    private func topic(of update: HostUpdate) -> Topic? {
        switch update {
        case .state: nil
        case .agent(let agent): .agent(agent.id)
        case .agentRemoved(let id): .agent(id)
        case .trigger(let status): .trigger(status.id)
        case .triggerRemoved(let id): .trigger(id)
        case .activity(let activity): .activity(activity.id)
        case .services: .services
        case .projects: .projects
        case .summary(let summary): .summary(summary.id)
        case .settings: .settings
        case .transcript(let id, _): .transcript(id)
        }
    }
}
#endif
