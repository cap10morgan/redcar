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
    /// The triggers that sent it back to its pull request since a person last spoke, once for each time.
    var sentBack: [Trigger.ID]?
    /// What they sent, until Claude has read it. If the conversation turns out to be gone, a new agent does it.
    var errands: [Errand]?
    /// Pull requests it made. `Agent.pullRequest` knows only those from the branch Redcar gave it.
    var pullRequests: [PullRequestAddress]?
    /// A person stopped it, so only a person has it carry on.
    var isHeld: Bool?
    /// The agent triggers that led to this agent, to stop them setting each other off for ever.
    var lineage: [Trigger.ID] = []
    /// The last thing it asked that a standing answer could cover, kept after it is answered:
    /// people decide to "always answer like this" with the answer already given.
    var lastQuestion: String?
    /// A question it ended a turn with, until someone answers it, even while something else goes on.
    var openQuestion: Agent.Request?
    /// That question while its answer is queued, in case the answer is taken back.
    var answeredQuestion: Agent.Request?
    /// Questions that were open when it was sent back to its pull request. They come back once it is done there, the
    /// latest first.
    var parkedQuestions: [ParkedQuestion]?
    /// The request with which one of those was asked again. Claude has done other things since, so its answer says to
    /// which question it belongs.
    var askedAgain: String?
    /// Set while it waits for a yes to the folder's own settings.
    var folderRequest: FolderRequest?
    /// Its place in the queue, while queued.
    var queuedAt: Date?
    /// Its Claude Code, while that runs. If Redcar is cut off, it goes on until its turn is over.
    var process: KnownProcess?
    /// What its trigger asked of it. Kept to find its project, and to do the same in another one.
    var job: Job?

    struct Job: Codable, Hashable, Sendable {
        /// With the prompt filled in.
        var plan: AgentPlan
        /// The prompt as the trigger has it. Unlike the one in `plan`, it holds nothing that other people wrote.
        var template: String
        var event: TriggerEvent
    }

    struct ParkedQuestion: Codable, Hashable, Sendable {
        var request: Agent.Request
        /// `lastQuestion`, as it was for this one.
        var asked: String?
    }

    struct Errand: Codable, Hashable, Sendable {
        var trigger: Trigger.ID
        var name: String
        var job: Job
        /// The one in `outbox` that says so.
        var message = ""
    }

    struct Start: Codable, Sendable {
        var prompt: String
        var images: [Data] = []
        /// Still to be made.
        var needsWorktree: Bool
        /// Name for the worktree and branch.
        var slug: String
        var isInTranscript = false
        /// Only from 1.0: the GitHub repository it is about, which wasn't one of the projects.
        var repository: String?
        /// Set until it has a folder to work in.
        var search: Search?
    }

    /// What counts while an agent's folder is being found.
    struct Search: Codable, Sendable {
        /// It was told to ask before it starts, and nobody has said yes yet.
        var asksFirst = false
        /// A person named the repository, so it may be cloned whoever owns it.
        var isNamed = false
    }

    struct Outgoing: Codable, Sendable {
        var id = UUID().uuidString.lowercased()
        var text: String
        /// What Claude is told, if that is more than people see.
        var inFull: String?
        var images: [Data] = []
        /// The trigger that wrote it, if no person did.
        var answeredBy: String?
        /// False while it waits behind work in progress and shows as a queued message.
        var isInTranscript: Bool
    }
}
#endif
