import Foundation

/// One Claude Code conversation doing one job.
public struct Agent: Codable, Hashable, Identifiable, Sendable {
    /// In the order the UI lists them.
    public enum State: String, Codable, Hashable, Sendable, CaseIterable {
        case waiting, working, queued, finished, failed, stopped
    }

    /// Why the agent exists.
    public enum Reason: Codable, Hashable, Sendable {
        /// Someone started it by hand. `device` is nil for the host itself.
        case person(device: String?)
        case trigger(id: Trigger.ID, name: String, event: String, url: URL?)
    }

    public var id: UUID
    public var title: String
    public var reason: Reason
    public var state: State
    /// What it is doing now, or how it ended. One line, always filled in.
    public var activity: String
    /// Set exactly when `state` is `.waiting`.
    public var request: Request?
    /// The final answer of the last turn, or why it failed.
    public var outcome: String?
    /// A `Place` as text. Empty while Redcar is finding it, or asking for it.
    public var projectPath: String
    /// Why it works there, in a sentence, when Redcar chose the project or had to ask a person. An agent that has this
    /// can be started over somewhere else.
    public var projectReason: String?
    /// Where it really works: the project, or its own worktree.
    public var workingPath: String
    public var branch: String?
    public var model: String?
    public var effort: Effort?
    public var permissionMode: PermissionMode
    public var createdAt: Date
    public var updatedAt: Date
    /// Finished or failed since anyone last looked.
    public var isUnread: Bool
    public var costUSD: Double?
    public var changes: ChangeCount?
    /// Work in its folder that is on no remote. Nil if that isn't known, or if it isn't a git repository.
    public var unpushed: Unpushed?
    /// The pull request for `branch`, once there is one.
    public var pullRequest: PullRequest?
    /// How full Claude's context window is, 0 to 1.
    public var contextUsed: Double?
    /// Claude's usage limit was hit; it can carry on after this.
    public var limitedUntil: Date?
    /// Messages sent while it was working that it hasn't picked up yet.
    public var queuedMessages: [String]
    /// `claude --resume` id, once known.
    public var claudeSession: String?
    /// True while Claude has arranged to come back to this by itself later. `.stop` puts an end to that,
    /// also when the agent has finished.
    public var isScheduled: Bool?

    public init(id: UUID = UUID(), title: String, reason: Reason, state: State, activity: String, request: Request? = nil, outcome: String? = nil, projectPath: String, projectReason: String? = nil, workingPath: String? = nil, branch: String? = nil, model: String? = nil, effort: Effort? = nil, permissionMode: PermissionMode = .acceptEdits, createdAt: Date = .now, updatedAt: Date = .now, isUnread: Bool = false, costUSD: Double? = nil, changes: ChangeCount? = nil, unpushed: Unpushed? = nil, pullRequest: PullRequest? = nil, contextUsed: Double? = nil, limitedUntil: Date? = nil, queuedMessages: [String] = [], claudeSession: String? = nil, isScheduled: Bool? = nil) {
        self.id = id
        self.title = title
        self.reason = reason
        self.state = state
        self.activity = activity
        self.request = request
        self.outcome = outcome
        self.projectPath = projectPath
        self.projectReason = projectReason
        self.workingPath = workingPath ?? projectPath
        self.branch = branch
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isUnread = isUnread
        self.costUSD = costUSD
        self.changes = changes
        self.unpushed = unpushed
        self.pullRequest = pullRequest
        self.contextUsed = contextUsed
        self.limitedUntil = limitedUntil
        self.queuedMessages = queuedMessages
        self.claudeSession = claudeSession
        self.isScheduled = isScheduled
    }

    public var projectName: String { (projectPath as NSString).lastPathComponent }

    /// What a waiting agent needs from the user.
    public struct Request: Codable, Hashable, Identifiable, Sendable {
        public enum Kind: Codable, Hashable, Sendable {
            /// A trigger wants to start this agent and was told to ask first.
            case start(prompt: String)
            /// It can't start before someone says where. Answered with `Reply.start(in:)`.
            case place(PlaceQuestion)
            /// Claude asked one or more questions with choices.
            case questions([Question])
            case permission(Permission)
            /// Claude finished planning and wants a yes before changing anything.
            case plan(String)
            /// Claude ended its turn with a question in plain words.
            case message(String)
        }

        /// Changes with every request, so a late answer can't land on a newer question.
        public var id: String
        public var kind: Kind
        /// Redcar is finding out whether a standing answer covers it. Nobody needs to be called yet.
        public var isBeingChecked: Bool

        public init(id: String = UUID().uuidString, kind: Kind, isBeingChecked: Bool = false) {
            self.id = id
            self.kind = kind
            self.isBeingChecked = isBeingChecked
        }

        /// The request as one line of text.
        public var summary: String {
            switch kind {
            case .start: "Wants to start"
            case .place: "Which project should this be in?"
            case .questions(let questions): questions.first?.text ?? "Has a question"
            case .permission(let permission): permission.summary
            case .plan: "Has a plan for you to approve"
            case .message(let text): text
            }
        }
    }

    public struct Question: Codable, Hashable, Identifiable, Sendable {
        public struct Option: Codable, Hashable, Identifiable, Sendable {
            public var label: String
            public var detail: String
            public var id: String { label }
            public init(label: String, detail: String = "") {
                self.label = label
                self.detail = detail
            }
        }

        public var text: String
        public var header: String
        public var options: [Option]
        public var allowsSeveral: Bool
        public var id: String { text }

        public init(text: String, header: String = "", options: [Option], allowsSeveral: Bool = false) {
            self.text = text
            self.header = header
            self.options = options
            self.allowsSeveral = allowsSeveral
        }
    }

    public struct Permission: Codable, Hashable, Sendable {
        public var tool: String
        /// The command, path or address, in full. Never shortened: people approve what they can read.
        /// For a tool that writes a file: its path, and after an empty line the change as a unified diff.
        public var detail: String
        /// What "Always allow" would allow, as Claude Code words the rule. Nil if it offers none.
        public var alwaysRule: String?
        /// The same one by one, when there may be several.
        public var alwaysRules: [String]?

        public init(tool: String, detail: String, alwaysRule: String? = nil, alwaysRules: [String]? = nil) {
            self.tool = tool
            self.detail = detail
            self.alwaysRule = alwaysRule
            self.alwaysRules = alwaysRules
        }

        /// What it is about, without the details. Claude Code's own tools go by names few people know.
        public var summary: String {
            switch tool {
            case "Bash", "PowerShell": "Wants to run a command"
            case "Edit", "MultiEdit", "NotebookEdit": "Wants to edit a file"
            case "Write": "Wants to write a file"
            case "Read": "Wants to read a file"
            case "Grep", "Glob", "LS": "Wants to search files"
            case "WebFetch": "Wants to open a web page"
            case "WebSearch": "Wants to search the web"
            case "Skill": "Wants to use a skill"
            default: "Wants to use \(tool)"
            }
        }

        /// The file this is about, without the change to it. For other tools the first line of `detail`.
        public var path: String { detail.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? detail }
        /// What would be written, for a tool that writes a file.
        public var diff: String? { detail.range(of: "\n\n@@ ").map { String(detail[detail.index($0.lowerBound, offsetBy: 2)...]) } }
    }

    public struct PullRequest: Codable, Hashable, Sendable {
        public enum State: String, Codable, Hashable, Sendable { case draft, open, merged, closed }
        public enum Checks: String, Codable, Hashable, Sendable { case none, running, passed, failed }
        public enum Review: String, Codable, Hashable, Sendable { case none, waiting, approved, changesRequested }
        public var number: Int
        public var url: URL
        public var state: State
        public var checks: Checks
        public var review: Review
        public init(number: Int, url: URL, state: State, checks: Checks = .none, review: Review = .none) {
            self.number = number
            self.url = url
            self.state = state
            self.checks = checks
            self.review = review
        }
    }

    /// What would be lost with this folder.
    public struct Unpushed: Codable, Hashable, Sendable {
        /// Not committed, new files included.
        public var files: Int
        public var commits: Int
        /// Those of `commits` that aren't on what is checked out, so pushing from the folder leaves them behind.
        public var away: Int
        public var stashes: Int
        /// Repositories inside the folder with such work of their own.
        public var inside: Int
        /// Whether there is anywhere to push to.
        public var hasRemote: Bool
        /// Git can't tell at the moment, so there may be more than this.
        public var isUnsure: Bool

        public init(files: Int, commits: Int, away: Int = 0, stashes: Int = 0, hasRemote: Bool = true, inside: Int = 0, isUnsure: Bool = false) {
            self.files = files
            self.commits = commits
            self.away = away
            self.stashes = stashes
            self.inside = inside
            self.hasRemote = hasRemote
            self.isUnsure = isUnsure
        }

        /// What is saved may be from a version that counted less. It is looked at anew anyway.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            func count(_ key: CodingKeys) throws -> Int { try values.decodeIfPresent(Int.self, forKey: key) ?? 0 }
            self.init(files: try count(.files), commits: try count(.commits), away: try count(.away), stashes: try count(.stashes),
                      hasRemote: try values.decodeIfPresent(Bool.self, forKey: .hasRemote) ?? true, inside: try count(.inside),
                      isUnsure: try values.decodeIfPresent(Bool.self, forKey: .isUnsure) ?? false)
        }

        /// Whether committing and pushing in the folder would send any of it.
        public var canBeSent: Bool { files > 0 || commits > away }
        /// Certainly nothing. Not knowing is not the same as nothing.
        public var isEmpty: Bool { files == 0 && commits == 0 && stashes == 0 && inside == 0 && !isUnsure }
    }

    public var hasUnpushedWork: Bool { unpushed?.isEmpty == false }

    public struct ChangeCount: Codable, Hashable, Sendable {
        public var files: Int
        public var added: Int
        public var removed: Int
        public init(files: Int, added: Int, removed: Int) {
            self.files = files
            self.added = added
            self.removed = removed
        }
    }
}

/// How a person (or a standing answer) responds to an agent.
public enum Reply: Codable, Hashable, Sendable {
    /// A message. Also answers a question in the user's own words.
    case text(String, images: [Data] = [])
    /// Chosen option labels, or typed text, by question text.
    case answers([String: [String]])
    /// Yes to a start request or a permission.
    case allow
    /// Yes, and add the rule Claude Code suggested.
    case allowAlways
    case deny(reason: String?)
    /// Yes to a start request, or the answer to a question about the project: start, and work here.
    case start(in: Place)
}

/// One entry in an agent's conversation. Entries are updated in place by `id`.
public struct TranscriptItem: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        /// `answeredBy` is the trigger that replied, when it wasn't a person.
        case user(text: String, answeredBy: String?, imageCount: Int)
        case assistant(text: String)
        case tool(ToolUse)
        case note(String)
        case problem(String)
    }

    public struct ToolUse: Codable, Hashable, Sendable {
        public enum Status: String, Codable, Hashable, Sendable { case running, done, failed, denied }
        public var name: String
        public var detail: String
        public var status: Status
        public var output: String?
        public init(name: String, detail: String, status: Status, output: String? = nil) {
            self.name = name
            self.detail = detail
            self.status = status
            self.output = output
        }
    }

    public var id: String
    public var date: Date
    public var kind: Kind

    public init(id: String = UUID().uuidString, date: Date = .now, kind: Kind) {
        self.id = id
        self.date = date
        self.kind = kind
    }
}

/// What an agent changed in its working folder.
public struct Changes: Codable, Hashable, Sendable {
    public enum Scope: String, Codable, Hashable, Sendable, CaseIterable {
        /// Everything since the branch left its base, committed or not.
        case branch
        case uncommitted
    }

    public struct File: Codable, Hashable, Identifiable, Sendable {
        public enum Status: String, Codable, Hashable, Sendable { case added, modified, deleted, renamed }
        public var path: String
        public var status: Status
        public var added: Int
        public var removed: Int
        /// Unified diff text. Nil when binary or too large to show.
        public var diff: String?
        public var id: String { path }
        public init(path: String, status: Status, added: Int, removed: Int, diff: String?) {
            self.path = path
            self.status = status
            self.added = added
            self.removed = removed
            self.diff = diff
        }
    }

    public var base: String
    public var files: [File]
    /// Why there is nothing to show, for example "Not a git repository".
    public var note: String?

    public init(base: String = "", files: [File] = [], note: String? = nil) {
        self.base = base
        self.files = files
        self.note = note
    }
}

/// Everything the user should see before committing, pushing or opening a pull request.
public struct ShipPlan: Codable, Hashable, Sendable {
    public var branch: String
    public var base: String
    /// `origin`'s address, so it is clear where a push goes.
    public var remote: String?
    /// The commit the branch is at. What is sent is this one, or nothing.
    public var head: String?
    public var uncommittedFiles: [String]
    /// Subjects of commits not on the remote yet, newest first.
    public var unpushedCommits: [String]
    public var suggestedMessage: String
    public var suggestedTitle: String
    public var suggestedBody: String
    public var pullRequest: Agent.PullRequest?
    /// Why shipping isn't possible, for example "Not a git repository".
    public var problem: String?

    public init(branch: String = "", base: String = "", remote: String? = nil, uncommittedFiles: [String] = [], unpushedCommits: [String] = [], suggestedMessage: String = "", suggestedTitle: String = "", suggestedBody: String = "", pullRequest: Agent.PullRequest? = nil, problem: String? = nil, head: String? = nil) {
        self.branch = branch
        self.head = head
        self.base = base
        self.remote = remote
        self.uncommittedFiles = uncommittedFiles
        self.unpushedCommits = unpushedCommits
        self.suggestedMessage = suggestedMessage
        self.suggestedTitle = suggestedTitle
        self.suggestedBody = suggestedBody
        self.pullRequest = pullRequest
        self.problem = problem
    }
}

/// A `/command` or skill the composer can complete.
public struct SlashCommand: Codable, Hashable, Identifiable, Sendable {
    /// Without the slash.
    public var name: String
    public var detail: String
    public var id: String { name }
    public init(name: String, detail: String) {
        self.name = name
        self.detail = detail
    }
}
