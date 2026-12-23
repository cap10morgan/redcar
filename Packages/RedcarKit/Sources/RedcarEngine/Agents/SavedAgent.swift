#if os(macOS)
import Foundation
import RedcarModel

/// `agent.json`: the `Agent`, plus under `redcar` what this Mac needs to carry on with it.
struct SavedAgent: Codable, Sendable {
    var agent: Agent
    var work: PendingWork

    private enum Key: CodingKey { case redcar }

    init(agent: Agent, work: PendingWork) {
        self.agent = agent
        self.work = work
    }

    init(from decoder: any Decoder) throws {
        agent = try Agent(from: decoder)
        work = try decoder.container(keyedBy: Key.self).decodeIfPresent(PendingWork.self, forKey: .redcar) ?? PendingWork()
    }

    func encode(to encoder: any Encoder) throws {
        try agent.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(work, forKey: .redcar)
    }

    static func path(_ id: Agent.ID) -> String { "agents/\(id.uuidString)/agent.json" }
}

/// Things asked of an agent that Claude hasn't taken on yet. Kept on disk so that quitting,
/// a crash of Claude Code, or a full queue never loses what someone wrote.
struct PendingWork: Codable, Sendable {
    /// The opening prompt, until Claude has begun to answer it.
    var start: Start?
    /// Messages written but not picked up.
    var outbox: [Outgoing] = []
    /// Replies sent by triggers since a person last spoke.
    var automaticAnswers = 0
    /// The triggers that sent them. Each has its say once, or it would answer what came of its own answer.
    var repliers: [Trigger.ID]?
    /// The agent triggers that led to this agent, to stop them setting each other off for ever.
    var lineage: [Trigger.ID] = []
    /// The last thing it asked that a standing answer could cover, kept after it is answered:
    /// people decide to "always answer like this" with the answer already given.
    var lastQuestion: String?
    /// A question it ended a turn with, until someone answers it, even while something else goes on.
    var openQuestion: Agent.Request?
    /// That question while its answer is queued, in case the answer is taken back.
    var answeredQuestion: Agent.Request?
    /// Set while it waits for a yes to the folder's own settings.
    var folderRequest: FolderRequest?
    /// Its place in the queue, while queued.
    var queuedAt: Date?
    /// Its Claude Code, while that runs. If Redcar is cut off, it goes on until its turn is over.
    var process: KnownProcess?

    struct Start: Codable, Sendable {
        var prompt: String
        var images: [Data] = []
        /// Still to be made.
        var needsWorktree: Bool
        /// Name for the worktree and branch.
        var slug: String
        var isInTranscript = false
        /// The GitHub repository it is about, as `owner/name`, when no project was found for it yet.
        var repository: String?
    }

    struct Outgoing: Codable, Sendable {
        var id = UUID().uuidString.lowercased()
        var text: String
        var images: [Data] = []
        /// The trigger that wrote it, if no person did.
        var answeredBy: String?
        /// False while it waits behind work in progress and shows as a queued message.
        var isInTranscript: Bool
    }
}
#endif
