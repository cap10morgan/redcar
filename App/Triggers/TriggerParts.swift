import RedcarModel

/// A condition taken apart for editing. Every kind keeps its own fields, so switching
/// kinds and back loses nothing.
struct ConditionParts: Hashable {
    enum Kind: CaseIterable, Identifiable {
        case jira, github, agent, schedule, command
        var id: Self { self }

        var title: String {
            switch self {
            case .jira: "A change in Jira"
            case .github: "A change on GitHub"
            case .agent: "An agent"
            case .schedule: "A set time"
            case .command: "A script"
            }
        }
    }

    var kind: Kind
    var jiraQuery = ""
    var githubQuery = ""
    var agent = Trigger.AgentCondition(moment: .asks)
    var schedule = Trigger.Schedule(hour: 9, minute: 0)
    var script = ""
    var everySeconds = 300

    init(_ condition: Trigger.Condition) {
        switch condition {
        case .jira(let query): kind = .jira; jiraQuery = query
        case .github(let query): kind = .github; githubQuery = query
        case .agent(let condition): kind = .agent; agent = condition
        case .schedule(let value): kind = .schedule; schedule = value
        case .command(let text, let seconds): kind = .command; script = text; everySeconds = seconds
        }
    }

    var condition: Trigger.Condition {
        switch kind {
        case .jira: .jira(query: jiraQuery.withoutPadding)
        case .github: .github(query: githubQuery.withoutPadding)
        case .agent: .agent(agent)
        case .schedule: .schedule(schedule)
        case .command: .command(script: script, everySeconds: everySeconds)
        }
    }
}

/// An action taken apart for editing.
struct ActionParts: Hashable {
    enum Kind: CaseIterable, Identifiable {
        case startAgent, reply, notify, morningSummary
        var id: Self { self }

        var title: String {
            switch self {
            case .startAgent: "Start an agent"
            case .reply: "Answer the agent"
            case .notify: "Notify me"
            case .morningSummary: "Write my morning summary"
            }
        }
    }

    var kind: Kind
    var plan: AgentPlan
    var reply = ""
    var notice = ""

    /// `settings` fills in how an agent would work if the action isn't to start one yet.
    init(_ action: Trigger.Action, settings: HostSettings) {
        plan = AgentPlan(prompt: "", projectPath: "", model: settings.defaultModel, effort: settings.defaultEffort, permissionMode: settings.defaultPermissionMode, usesWorktree: settings.defaultUsesWorktree)
        switch action {
        case .startAgent(let value): kind = .startAgent; plan = value
        case .reply(let text): kind = .reply; reply = text
        case .notify(let text): kind = .notify; notice = text
        case .morningSummary: kind = .morningSummary
        }
    }

    var action: Trigger.Action {
        switch kind {
        case .startAgent: .startAgent(plan)
        case .reply: .reply(text: reply.withoutPadding)
        case .notify: .notify(text: notice.withoutPadding)
        case .morningSummary: .morningSummary
        }
    }
}

extension Trigger {
    // What the host does about an agent's questions, said wherever a trigger for them is made.
    static let asksYouFirst = "Permission requests and plans always come to you."
    static let answersOnce = "The trigger answers each agent once, then leaves its questions to you until you have answered one or written to it."

    /// Whether an agent without a project works in the one that the pull request or issue belongs to.
    var findsProject: Bool { if case .github = when { true } else { false } }

    /// Why this can't be turned on from here, though it is complete. A script runs with nobody asked, so
    /// the host only takes a yes to it on the Mac itself.
    @MainActor func needsItsMac(_ host: HostModel) -> String? {
        guard case .command(let script, _) = when, !host.isLocal, !host.state.runs(script, for: id) else { return nil }
        return "A script can only be turned on at \(host.state.host.name) itself. Save this turned off, then turn it on there."
    }

    /// What to fill in before this can be turned on. Nil when it is complete.
    var missing: String? {
        switch when {
        case .jira(let query) where query.withoutPadding.isEmpty: return "Enter a Jira search."
        case .github(let query) where query.withoutPadding.isEmpty: return "Enter a GitHub search."
        case .schedule(let schedule) where schedule.weekdays.isEmpty: return "Choose at least one day."
        case .command(let script, _) where script.withoutPadding.isEmpty: return "Enter a script."
        default: break
        }
        switch then {
        case .startAgent(let plan) where plan.projectPath.isEmpty && !findsProject: return "Choose a project for the agent to work in."
        case .startAgent(let plan) where plan.prompt.withoutPadding.isEmpty: return "Say what the agent should do."
        case .reply(let text) where text.withoutPadding.isEmpty: return "Enter the answer to give."
        case .reply:
            guard case .agent = when else { return "Only an agent can be answered. Choose something else to do." }
        case .notify(let text) where text.withoutPadding.isEmpty: return "Enter what to tell you."
        default: break
        }
        return nil
    }
}
