import RedcarModel
import SwiftUI

/// Everything about an agent that isn't the conversation. Shown in the inspector.
struct AgentInfo: View {
    let host: HostModel
    let agent: Agent
    let openTrigger: (Trigger.ID) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section("Why it exists") {
                switch agent.reason {
                case .person:
                    Text(AgentWords.reason(agent.reason))
                case .trigger(let id, let name, let event, let url):
                    if let url { Link(event, destination: url) } else { Text(event) }
                    LabeledContent("Trigger") {
                        Button(name) { openTrigger(id) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                            .multilineTextAlignment(.trailing)
                    }
                }
                LabeledContent("Started") { Text(agent.createdAt, format: .relative(presentation: .named)) }
            }
            Section("Where it works") {
                LabeledContent("Project", value: agent.projectName)
                if let branch = agent.branch { LabeledContent("Branch", value: branch) }
                LabeledContent("Folder") {
                    Text(agent.workingPath).truncationMode(.head).lineLimit(2).help(agent.workingPath)
                }
                UnpushedLabel(agent: agent)
                if !host.isLocal || app.hosts.count > 1 { LabeledContent("Mac", value: host.state.host.name) }
                if let pull = agent.pullRequest {
                    Link(destination: pull.url) { PullRequestLabel(pull: pull) }
                }
            }
            Section("Claude") {
                ModelField(model: host.model(of: agent))
                EffortField(effort: host.effort(of: agent))
                PermissionModeField(mode: host.permissionMode(of: agent))
                if let used = agent.contextUsed {
                    LabeledContent("Context used") { Text(used, format: .percent.precision(.fractionLength(0))) }
                }
                if let cost = agent.costUSD {
                    LabeledContent("Cost") { Text(cost, format: .currency(code: "USD")) }
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
    }
}

/// A pull request's number, state, checks and review, in words.
struct PullRequestLabel: View {
    let pull: Agent.PullRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("#\(String(pull.number)) \(state)", systemImage: "arrow.triangle.pull")
            if let checks { Label(checks.text, systemImage: checks.symbol).foregroundStyle(checks.color) }
            if let review { Label(review.text, systemImage: review.symbol).foregroundStyle(Color.secondary) }
        }
        .labelStyle(.titleAndIcon)
    }

    private var state: String {
        switch pull.state {
        case .draft: "Draft"
        case .open: "Open"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    private var checks: (text: String, symbol: String, color: Color)? {
        switch pull.checks {
        case .none: nil
        case .running: ("Checks running", "circle.dotted", .secondary)
        case .passed: ("Checks passed", "checkmark.circle.fill", .signalGreen)
        case .failed: ("Checks failed", "exclamationmark.triangle.fill", .red)
        }
    }

    private var review: (text: String, symbol: String)? {
        switch pull.review {
        case .none: nil
        case .waiting: ("Waiting for review", "clock")
        case .approved: ("Approved", "checkmark")
        case .changesRequested: ("Changes requested", "arrow.uturn.left")
        }
    }
}
