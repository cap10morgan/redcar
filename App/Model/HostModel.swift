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
    /// Why a transcript that is wanted couldn't be loaded.
    private(set) var transcriptProblems: [Agent.ID: String] = [:]
    /// Open transcripts that are here from their beginning. The newest entries can come first.
    private var wholeTranscripts: Set<Agent.ID> = []
    /// Words typed for a request that has gone, for the card to mention. They are with the agent's message by then.
    var leftovers: [Agent.ID: Leftover] = [:]
    /// The last command that failed, for an alert.
    var problem: String? { didSet { isInDoubt = false } }
    /// `problem` is about a command that may have been carried out.
    private(set) var isInDoubt = false
    static let doubtTitle = "Nobody can tell whether that worked"

    struct Leftover: Equatable {
        var words: String
        /// They were sent, and nobody can tell whether they arrived.
        var isUnconfirmed = false
    }

    @ObservationIgnored private let client: any HostClient
    private var listening: Task<Void, Never>?
    @ObservationIgnored private var openCounts: [Agent.ID: Int] = [:]
    /// Transcripts on their way, oldest first, each with the entries that have arrived since it was asked for.
    private var loads: [(id: UUID, agent: Agent.ID, arrivals: [TranscriptItem])] = []
    @ObservationIgnored private var messages: [Agent.ID: MessageModel] = [:]
    @ObservationIgnored private var answers: [Agent.ID: AnswerModel] = [:]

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
            settleAnswers()
            // A reconnect starts a new viewer on the host, which hasn't opened anything yet.
            for id in openCounts.keys { Task { await loadTranscript(id) } }
        case .transcript(let id, let items):
            guard openCounts[id] != nil else { return }
            merge(items, into: id)
            for i in loads.indices where loads[i].agent == id { loads[i].arrivals = Self.merged(loads[i].arrivals, items) }
        case .agent:
            state.apply(update)
            settleAnswers()
        case .agentRemoved(let id):
            transcripts[id] = nil
            wholeTranscripts.remove(id)
            state.apply(update)
            settleAnswers()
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
            return try await perform(command) {}
        } catch is CancellationError {
            return nil
        } catch is UnconfirmedError {
            reportDoubt("The connection was lost before \(state.host.name) answered. Look before you try again.")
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

    /// The same, but when the connection goes it says so through `whenUnsure` and waits for the host to say what
    /// became of the command, however long that takes. Throws `UnconfirmedError` only if nobody will ever know,
    /// once the host is back to be looked at.
    func perform(_ command: HostCommand, whenUnsure: () -> Void) async throws -> HostResult {
        do { return try await client.perform(command) } catch let error as UnconfirmedError {
            whenUnsure()
            // Goes on when a sheet that waits for it is closed.
            return try await Task {
                do { return try await error.outcome() } catch let error as UnconfirmedError {
                    await isBack()
                    throw error
                }
            }.value
        }
    }

    /// Waits until the host is there and has said how things are now. False if it never will, because it was removed.
    @discardableResult
    func isBack() async -> Bool {
        while !Task.isCancelled {
            for await isOver in Observations({ self.connection == .connected || self.listening == nil }) where isOver { break }
            guard listening != nil else { return false }
            // It tells its state before it answers anything, so this answer comes after it.
            if (try? await client.perform(.closeTranscript(UUID()))) != nil { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    func reportDoubt(_ words: String) {
        problem = words
        isInDoubt = true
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
        wholeTranscripts.remove(id)
        transcriptProblems[id] = nil
        Task { _ = try? await client.perform(.closeTranscript(id)) }
    }

    /// Also for trying again after `transcriptProblems` said why it failed.
    func loadTranscript(_ id: Agent.ID) async {
        let load = UUID()
        loads.append((load, id, []))
        transcriptProblems[id] = nil
        let result: Result<HostResult, any Error>
        do { result = .success(try await client.perform(.openTranscript(id))) } catch { result = .failure(error) }
        // Gone if a later one has already answered.
        guard let index = loads.firstIndex(where: { $0.id == load }) else { return }
        let arrivals = loads.remove(at: index).arrivals
        guard openCounts[id] != nil else { return }
        switch result {
        case .success(.transcript(let items)):
            loads = loads[..<index].filter { $0.agent != id } + loads[index...]
            transcripts[id] = Self.merged(items, arrivals)
            wholeTranscripts.insert(id)
        case .success: break
        case .failure(let error):
            guard !(error is CancellationError), !loads.contains(where: { $0.agent == id }) else { return }
            if transcripts[id] == nil {
                transcriptProblems[id] = error.localizedDescription
            } else if hasWholeTranscript(id) {
                problem = error.localizedDescription
            }
        }
    }

    func hasWholeTranscript(_ id: Agent.ID) -> Bool { wholeTranscripts.contains(id) }
    func isLoadingTranscript(_ id: Agent.ID) -> Bool { loads.contains { $0.agent == id } }

    /// How often this has been said to an agent since shortly before `date`, as far as is known here. Messages
    /// that wait to be read count too. The host's clock may be a little off.
    func count(of isIt: (String) -> Bool, saidTo id: Agent.ID, since date: Date) -> Int {
        let said = (transcripts[id] ?? []).count { item in
            guard case .user(let text, nil, _) = item.kind else { return false }
            return item.date > date.addingTimeInterval(-300) && isIt(text)
        }
        return said + (agent(id)?.queuedMessages.count(where: isIt) ?? 0)
    }

    /// The same once the host is there and has sent its latest. Nil if it has been removed.
    func recount(of isIt: (String) -> Bool, saidTo id: Agent.ID, since date: Date) async -> Int? {
        openCounts[id, default: 0] += 1
        defer { closeTranscript(id) }
        repeat {
            guard await isBack() else { return nil }
            await loadTranscript(id)
        } while connection != .connected
        return count(of: isIt, saidTo: id, since: date)
    }

    // MARK: Writing

    /// The message being written to an agent.
    func message(to id: Agent.ID) -> MessageModel {
        if let known = messages[id] { return known }
        let new = MessageModel(agent: id, host: self.id)
        messages[id] = new
        new.lookForUnconfirmed(on: self)
        return new
    }

    /// The answer being given to what an agent asks.
    func answer(to request: Agent.Request, of id: Agent.ID) -> AnswerModel {
        if let known = answers[id], known.request == request.id { return known }
        let new = AnswerModel(agent: id, request: request.id)
        answers[id] = new
        return new
    }

    /// Lets go of answers to requests that are no longer open. One that is being sent sees to itself.
    private func settleAnswers() {
        for (id, answer) in answers where !isOpen(answer) {
            answers[id] = nil
            if !answer.isSending { keepWords(of: answer) }
        }
    }

    func isOpen(_ answer: AnswerModel) -> Bool { agent(answer.agent)?.request?.id == answer.request }

    /// Puts what was typed for a request that has gone into the message to its agent.
    func keepWords(of answer: AnswerModel) {
        guard let words = answer.typed, agent(answer.agent) != nil else { return }
        message(to: answer.agent).add(AgentDraft(text: words))
        leftovers[answer.agent] = Leftover(words: words)
    }

    /// Moves a queued message back to where it was written, once the host has let go of it. False means it
    /// hasn't, and an alert says why.
    func takeBack(_ text: String, from id: Agent.ID) async -> Bool {
        switch await attempt(.unqueueMessage(id, text)) {
        case nil:
            // It may be neither in the queue any more nor here.
            if isInDoubt, let agent = agent(id), !agent.queuedMessages.contains(text) { message(to: id).setAside(AgentDraft(text: text)) }
            return false
        case .message(let text, let images)?: message(to: id).add(AgentDraft(text: text, images: images.map { .init(data: $0) }))
        default: message(to: id).add(AgentDraft(text: text))
        }
        return true
    }

    /// Removes an agent, stopping it first if it is working. False means it is still there and an alert says why.
    func remove(_ id: Agent.ID, deletingWorktree: Bool) async -> Bool {
        if agent(id)?.state == .working {
            guard await attempt(.stop(id)) != nil else { return false }
            // If it takes too long, the host refuses below and says so.
            for _ in 0..<300 where agent(id)?.state == .working { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return await attempt(.remove(id, deletingWorktree: deletingWorktree)) != nil
    }

    /// Removes agents that are over, one after the other, and says in an alert what stood in the way of any. Each
    /// is looked at again first: things may have changed since they were chosen. Returns those that are gone.
    func remove(_ ids: [Agent.ID], deletingWorktrees: Bool) async -> [Agent.ID] {
        var gone: [Agent.ID] = [], reason: String?
        for id in ids {
            guard let agent = agent(id), RemovalPlan.Obstacle(agent) == nil else { continue }
            do {
                _ = try await perform(.remove(id, deletingWorktree: deletingWorktrees && agent.hasOwnWorktree)) {}
                gone.append(id)
            } catch {
                reason = reason ?? error.localizedDescription
                if connection != .connected { break }
            }
        }
        let left = ids.count - gone.count
        if left > 0 { problem = "\(left == 1 ? "1 agent wasn’t" : "\(left) agents weren’t") removed. \(reason ?? "Something about \(left == 1 ? "it" : "them") changed in the meantime.")" }
        return gone
    }

    // MARK: Lookups

    func agent(_ id: Agent.ID) -> Agent? { state.agents.first { $0.id == id } }

    func agents(in agentState: Agent.State) -> [Agent] {
        state.agents.filter { $0.state == agentState }.sorted { $0.updatedAt > $1.updatedAt }
    }
}
