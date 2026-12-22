import Foundation
import Observation
import RedcarModel

/// One host as the UI sees it. Views read `state` and call the methods; they never
/// know whether the host is this Mac or another one.
@MainActor
@Observable
final class HostModel: Identifiable {
    enum Connection: Equatable {
        case connecting
        case connected
        /// Still showing the last known state while trying again.
        case lost(String)
        /// It turned this device away. Only pairing again helps.
        case notAllowed(String)
    }

    let id: UUID
    /// This Mac's own engine, or the demo standing in for it.
    let isLocal: Bool
    private(set) var state: HostState
    var connection: Connection = .connecting
    /// Transcripts of the agents currently open.
    private(set) var transcripts: [Agent.ID: [TranscriptItem]] = [:]
    /// The last command that failed, for an alert.
    var problem: String?

    @ObservationIgnored private let client: any HostClient
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var openCounts: [Agent.ID: Int] = [:]
    /// Entries that arrive while the whole transcript is still on its way. They are newer than it.
    @ObservationIgnored private var arrivals: [Agent.ID: [TranscriptItem]] = [:]

    init(info: HostInfo, isLocal: Bool, client: any HostClient) {
        id = info.id
        self.isLocal = isLocal
        self.client = client
        state = HostState(host: info)
    }

    func start() {
        guard listening == nil else { return }
        listening = Task { [weak self, client] in
            for await update in await client.updates() {
                guard let self else { return }
                self.receive(update)
            }
            self?.connection = .lost("Not connected")
        }
    }

    func stop() {
        listening?.cancel()
        listening = nil
    }

    private func receive(_ update: HostUpdate) {
        switch update {
        case .state:
            state.apply(update)
            connection = .connected
            // A reconnect starts a new viewer on the host, which hasn't opened anything yet.
            for id in openCounts.keys { Task { await loadTranscript(id) } }
        case .transcript(let id, let items):
            guard openCounts[id] != nil else { return }
            merge(items, into: id)
            if let arrived = arrivals[id] { arrivals[id] = Self.merged(arrived, items) }
        case .agentRemoved(let id):
            transcripts[id] = nil
            state.apply(update)
        default:
            state.apply(update)
        }
    }

    private func merge(_ items: [TranscriptItem], into id: Agent.ID) {
        transcripts[id] = Self.merged(transcripts[id] ?? [], items)
    }

    private static func merged(_ old: [TranscriptItem], _ new: [TranscriptItem]) -> [TranscriptItem] {
        var list = old
        for item in new {
            if let i = list.lastIndex(where: { $0.id == item.id }) { list[i] = item } else { list.append(item) }
        }
        return list
    }

    // MARK: Commands

    /// Runs a command and shows any failure as an alert. For buttons.
    func run(_ command: HostCommand) {
        Task { await attempt(command) }
    }

    /// Like `run`, for callers that need the result. Nil means it failed and the alert is up.
    @discardableResult
    func attempt(_ command: HostCommand) async -> HostResult? {
        do {
            return try await client.perform(command)
        } catch is CancellationError {
            return nil
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    /// For screens that show the error in place.
    func perform(_ command: HostCommand) async throws -> HostResult {
        try await client.perform(command)
    }

    /// Keep a transcript live while a view shows it. Balance with `closeTranscript`.
    func openTranscript(_ id: Agent.ID) async {
        openCounts[id, default: 0] += 1
        if openCounts[id] == 1 { await loadTranscript(id) }
    }

    func closeTranscript(_ id: Agent.ID) {
        guard let count = openCounts[id] else { return }
        if count > 1 { openCounts[id] = count - 1; return }
        openCounts[id] = nil
        transcripts[id] = nil
        Task { _ = try? await client.perform(.closeTranscript(id)) }
    }

    private func loadTranscript(_ id: Agent.ID) async {
        arrivals[id] = []
        let result = await attempt(.openTranscript(id))
        let arrived = arrivals.removeValue(forKey: id) ?? []
        guard case .transcript(let items)? = result, openCounts[id] != nil else { return }
        transcripts[id] = Self.merged(items, arrived)
    }

    // MARK: Lookups

    func agent(_ id: Agent.ID) -> Agent? { state.agents.first { $0.id == id } }
    func trigger(_ id: Trigger.ID) -> TriggerStatus? { state.triggers.first { $0.id == id } }

    func agents(in agentState: Agent.State) -> [Agent] {
        state.agents.filter { $0.state == agentState }.sorted { $0.updatedAt > $1.updatedAt }
    }
}
