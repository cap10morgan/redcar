import Foundation

/// A Mac running Redcar, as any viewer sees it.
public struct HostState: Codable, Hashable, Sendable {
    public var host: HostInfo
    public var agents: [Agent]
    public var triggers: [TriggerStatus]
    /// Newest first, at most `recentLimit`.
    public var recent: [Activity]
    public var services: [ServiceStatus]
    public var projects: [Project]
    /// Newest first.
    public var summaries: [MorningSummary]
    public var settings: HostSettings

    public static let recentLimit = 200

    public init(host: HostInfo, agents: [Agent] = [], triggers: [TriggerStatus] = [], recent: [Activity] = [], services: [ServiceStatus] = [], projects: [Project] = [], summaries: [MorningSummary] = [], settings: HostSettings = .init()) {
        self.host = host
        self.agents = agents
        self.triggers = triggers
        self.recent = recent
        self.services = services
        self.projects = projects
        self.summaries = summaries
        self.settings = settings
    }

    public mutating func apply(_ update: HostUpdate) {
        switch update {
        case .state(let state): self = state
        case .agent(let agent):
            if let i = agents.firstIndex(where: { $0.id == agent.id }) { agents[i] = agent } else { agents.append(agent) }
        case .agentRemoved(let id): agents.removeAll { $0.id == id }
        case .trigger(let status):
            if let i = triggers.firstIndex(where: { $0.id == status.id }) { triggers[i] = status } else { triggers.append(status) }
        case .triggerRemoved(let id): triggers.removeAll { $0.id == id }
        case .activity(let activity):
            recent.insert(activity, at: 0)
            if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        case .services(let services): self.services = services
        case .projects(let projects): self.projects = projects
        case .summary(let summary):
            if let i = summaries.firstIndex(where: { $0.id == summary.id }) { summaries[i] = summary } else { summaries.insert(summary, at: 0) }
        case .settings(let settings): self.settings = settings
        case .transcript: break
        }
    }
}

public struct HostInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var appVersion: String
    public init(id: UUID, name: String, appVersion: String) {
        self.id = id
        self.name = name
        self.appVersion = appVersion
    }
}

public struct Project: Codable, Hashable, Identifiable, Sendable {
    public var path: String
    public var isGitRepository: Bool
    public var lastUsed: Date?
    /// Shell commands to run in each new worktree, such as `npm install`.
    public var setupScript: String
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public init(path: String, isGitRepository: Bool, lastUsed: Date? = nil, setupScript: String = "") {
        self.path = path
        self.isGitRepository = isGitRepository
        self.lastUsed = lastUsed
        self.setupScript = setupScript
    }
}

/// Something Redcar noticed or did, for the Recent list.
public struct Activity: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case fired, started, asked, answered, answeredAutomatically, finished, failed, stopped, summary, device, problem, cloned
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var text: String
    public var agentID: Agent.ID?
    public var triggerID: Trigger.ID?
    /// The ticket or pull request this is about. Always https.
    public var url: URL?
    /// Redcar did nothing about it, so a person should hear of it.
    public var needsYou: Bool?

    public init(id: UUID = UUID(), date: Date = .now, kind: Kind, text: String, agentID: Agent.ID? = nil, triggerID: Trigger.ID? = nil, url: URL? = nil, needsYou: Bool? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.text = text
        self.agentID = agentID
        self.triggerID = triggerID
        self.url = url
        self.needsYou = needsYou
    }
}

/// Whether something Redcar depends on is usable.
public struct ServiceStatus: Codable, Hashable, Identifiable, Sendable {
    public enum Service: String, Codable, Hashable, Sendable, CaseIterable { case claude, github, jira }
    public enum Condition: Codable, Hashable, Sendable {
        case checking
        /// `account` is who is signed in, or the version for Claude Code.
        case ready(account: String)
        /// What to do about it, in words.
        case needsSetup(String)
        case problem(String)
    }

    /// What would help, where the app has a button for it.
    public enum Remedy: String, Codable, Hashable, Sendable {
        case install
        /// Nothing usable is at the path in the settings.
        case choosePath
    }

    public var service: Service
    public var condition: Condition
    public var remedy: Remedy?
    /// Where the host found the program, for Claude Code.
    public var location: String?
    public var id: Service { service }
    public init(service: Service, condition: Condition, remedy: Remedy? = nil, location: String? = nil) {
        self.service = service
        self.condition = condition
        self.remedy = remedy
        self.location = location
    }
}

public struct HostSettings: Codable, Hashable, Sendable {
    public var maxWorkingAgents: Int
    /// Path to `claude`. Empty means find it.
    public var claudePath: String
    /// Defaults for the New Agent sheet and for triggers Claude writes.
    public var defaultModel: String?
    public var defaultEffort: Effort?
    public var defaultPermissionMode: PermissionMode
    public var defaultUsesWorktree: Bool
    /// How often Jira and GitHub are checked.
    public var checkEverySeconds: Int
    /// Let paired devices connect to this Mac.
    public var allowsDevices: Bool
    /// Let agents that hit Claude's usage limit carry on by themselves when it ends.
    public var resumesAfterLimit: Bool
    /// The GitHub search for pull requests waiting for the user's review, for the morning summary.
    /// Empty means those that ask for it.
    public var reviewSearch: String
    /// The folder that repositories are cloned into. Nil means next to the other projects.
    public var cloneFolder: String?

    public init(maxWorkingAgents: Int = 4, claudePath: String = "", defaultModel: String? = nil, defaultEffort: Effort? = nil, defaultPermissionMode: PermissionMode = .acceptEdits, defaultUsesWorktree: Bool = true, checkEverySeconds: Int = 60, allowsDevices: Bool = false, resumesAfterLimit: Bool = false, reviewSearch: String = "", cloneFolder: String? = nil) {
        self.maxWorkingAgents = maxWorkingAgents
        self.claudePath = claudePath
        self.defaultModel = defaultModel
        self.defaultEffort = defaultEffort
        self.defaultPermissionMode = defaultPermissionMode
        self.defaultUsesWorktree = defaultUsesWorktree
        self.checkEverySeconds = checkEverySeconds
        self.allowsDevices = allowsDevices
        self.resumesAfterLimit = resumesAfterLimit
        self.reviewSearch = reviewSearch
        self.cloneFolder = cloneFolder
    }
}

/// What to know before standup.
public struct MorningSummary: Codable, Hashable, Identifiable, Sendable {
    public enum State: Codable, Hashable, Sendable {
        case writing, ready
        case failed(String)
    }

    public struct Line: Codable, Hashable, Identifiable, Sendable {
        public var text: String
        public var url: URL?
        public var agentID: Agent.ID?
        public var id: String { text + (url?.absoluteString ?? "") }
        public init(text: String, url: URL? = nil, agentID: Agent.ID? = nil) {
            self.text = text
            self.url = url
            self.agentID = agentID
        }
    }

    public var id: UUID
    public var date: Date
    /// Start of the period it covers.
    public var since: Date
    public var state: State
    public var headline: String
    public var yesterday: [Line]
    public var today: [Line]
    public var blockers: [Line]
    public var needsYou: [Line]
    /// Sources that couldn't be read, in words.
    public var gaps: [String]

    public init(id: UUID = UUID(), date: Date = .now, since: Date, state: State, headline: String = "", yesterday: [Line] = [], today: [Line] = [], blockers: [Line] = [], needsYou: [Line] = [], gaps: [String] = []) {
        self.id = id
        self.date = date
        self.since = since
        self.state = state
        self.headline = headline
        self.yesterday = yesterday
        self.today = today
        self.blockers = blockers
        self.needsYou = needsYou
        self.gaps = gaps
    }
}
