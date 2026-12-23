import Foundation

/// "When X, do Y." Standing answers and the morning summary are triggers too.
public struct Trigger: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isOn: Bool
    public var when: Condition
    public var then: Action
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, isOn: Bool = false, when: Condition, then: Action, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.isOn = isOn
        self.when = when
        self.then = then
        self.createdAt = createdAt
    }

    /// What makes a trigger fire.
    public enum Condition: Codable, Hashable, Sendable {
        /// An issue starts matching this JQL.
        case jira(query: String)
        /// An issue or pull request starts matching this GitHub search.
        case github(query: String)
        /// Something happens to one of Redcar's own agents.
        case agent(AgentCondition)
        case schedule(Schedule)
        /// A shell script prints one JSON object per line: `{id, title, url?, repo?, details?}`.
        case command(script: String, everySeconds: Int)
    }

    public struct AgentCondition: Codable, Hashable, Sendable {
        public enum Moment: String, Codable, Hashable, Sendable, CaseIterable {
            case asks, finishes, fails
        }

        public var moment: Moment
        /// Plain-language description of what the agent said or asked. For `asks` it completes "When an
        /// agent asks …", such as "whether to run the tests again". Nil matches everything.
        public var about: String?
        /// The exact question this came from. An identical question matches without asking Claude.
        public var example: String?
        /// Only agents started by this trigger. Nil means any agent.
        public var fromTrigger: Trigger.ID?

        public init(moment: Moment, about: String? = nil, example: String? = nil, fromTrigger: Trigger.ID? = nil) {
            self.moment = moment
            self.about = about
            self.example = example
            self.fromTrigger = fromTrigger
        }
    }

    public struct Schedule: Codable, Hashable, Sendable {
        public var hour: Int
        public var minute: Int
        /// `Calendar` weekday numbers: 1 is Sunday, 7 is Saturday.
        public var weekdays: Set<Int>

        public static let workdays: Set<Int> = [2, 3, 4, 5, 6]

        public init(hour: Int, minute: Int, weekdays: Set<Int> = Schedule.workdays) {
            self.hour = hour
            self.minute = minute
            self.weekdays = weekdays
        }
    }

    public enum Action: Codable, Hashable, Sendable {
        case startAgent(AgentPlan)
        /// Answers the agent that caused this. Only valid with an `agent` condition.
        case reply(text: String)
        case notify(text: String)
        case morningSummary
    }

    /// What the agent that made a pull request is told, if this trigger goes to that one. Only what is found on GitHub
    /// or by a script can be one, and an agent that carries on doesn't ask first.
    public var tellsAuthor: AgentPlan? {
        guard case .startAgent(let plan) = then, plan.goesToAuthor, !plan.asksFirst, when.canFindPullRequests else { return nil }
        return plan
    }
}

extension Trigger.Condition {
    public var canFindPullRequests: Bool {
        switch self {
        case .github, .command: true
        case .jira, .agent, .schedule: false
        }
    }
}

/// How to start an agent. Shared by triggers and the New Agent sheet.
public struct AgentPlan: Codable, Hashable, Sendable {
    /// May contain `{{title}}`, `{{url}}`, `{{key}}`, `{{repo}}`, `{{number}}`, `{{author}}`, `{{details}}`.
    public var prompt: String
    /// A `Place` as text. Empty in a trigger means that Redcar finds the project each time it fires, and clones
    /// it if need be. An agent that a person starts always has one.
    public var projectPath: String
    /// A Claude Code model alias or full name. Nil uses Claude Code's own default.
    public var model: String?
    public var effort: Effort?
    public var permissionMode: PermissionMode
    /// Work in a separate git worktree on a new branch, so agents don't collide.
    public var usesWorktree: Bool
    /// Wait for a yes before starting.
    public var asksFirst: Bool
    /// For a trigger about pull requests: the agent that made one is told instead, in the conversation it has, and a
    /// new one starts only if there is none. See `Trigger.tellsAuthor` for when it counts.
    public var goesToAuthor: Bool

    public init(prompt: String, projectPath: String, model: String? = nil, effort: Effort? = nil, permissionMode: PermissionMode = .acceptEdits, usesWorktree: Bool = true, asksFirst: Bool = false, goesToAuthor: Bool = false) {
        self.prompt = prompt
        self.projectPath = projectPath
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.usesWorktree = usesWorktree
        self.asksFirst = asksFirst
        self.goesToAuthor = goesToAuthor
    }
}

extension AgentPlan {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            prompt: try values.decode(String.self, forKey: .prompt), projectPath: try values.decode(String.self, forKey: .projectPath),
            model: try values.decodeIfPresent(String.self, forKey: .model), effort: try values.decodeIfPresent(Effort.self, forKey: .effort),
            permissionMode: try values.decode(PermissionMode.self, forKey: .permissionMode), usesWorktree: try values.decode(Bool.self, forKey: .usesWorktree),
            asksFirst: try values.decode(Bool.self, forKey: .asksFirst),
            // Not in what builds 1 to 3 saved.
            goesToAuthor: try values.decodeIfPresent(Bool.self, forKey: .goesToAuthor) ?? false
        )
    }
}

/// Raw values are what `claude --effort` accepts.
public enum Effort: String, Codable, Hashable, Sendable, CaseIterable {
    case low, medium, high, xhigh, max
}

/// Raw values are what `claude --permission-mode` accepts.
public enum PermissionMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Ask before edits and commands.
    case manual
    /// Edit files freely, ask before other things.
    case acceptEdits
    /// Claude Code decides what is safe to do without asking.
    case auto
    /// Read and plan only.
    case plan
}

/// A trigger plus how it is doing.
public struct TriggerStatus: Codable, Hashable, Identifiable, Sendable {
    public var trigger: Trigger
    public var lastChecked: Date?
    public var nextCheck: Date?
    public var lastFired: Date?
    /// Items that match right now, for `jira` and `github` triggers.
    public var matchCount: Int?
    /// Why the last check didn't work, in words the user can act on.
    public var problem: String?

    public var id: Trigger.ID { trigger.id }

    public init(trigger: Trigger, lastChecked: Date? = nil, nextCheck: Date? = nil, lastFired: Date? = nil, matchCount: Int? = nil, problem: String? = nil) {
        self.trigger = trigger
        self.lastChecked = lastChecked
        self.nextCheck = nextCheck
        self.lastFired = lastFired
        self.matchCount = matchCount
        self.problem = problem
    }
}

/// A trigger Claude wrote from a sentence, not saved yet.
public struct TriggerDraft: Codable, Hashable, Sendable {
    public var trigger: Trigger
    /// What Claude had to assume, or needs the user to fill in. One short sentence each.
    public var notes: [String]

    public init(trigger: Trigger, notes: [String] = []) {
        self.trigger = trigger
        self.notes = notes
    }
}

/// What a trigger would see if it were on right now.
public struct TriggerPreview: Codable, Hashable, Sendable {
    public struct Match: Codable, Hashable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var url: URL?
        /// Where an agent would work on this one, if that can be told without asking Claude. A repository is one
        /// that would be cloned.
        public var place: Place?
        /// Something else to know, such as that Redcar would ask before cloning.
        public var note: String?
        /// The title of the agent that made it, if that one would be told.
        public var author: String?
        public init(id: String, title: String, url: URL? = nil, place: Place? = nil, note: String? = nil, author: String? = nil) {
            self.id = id
            self.title = title
            self.url = url
            self.place = place
            self.note = note
            self.author = author
        }
    }

    public var matches: [Match]
    /// For schedules.
    public var nextRun: Date?
    public var problem: String?

    public init(matches: [Match] = [], nextRun: Date? = nil, problem: String? = nil) {
        self.matches = matches
        self.nextRun = nextRun
        self.problem = problem
    }
}
