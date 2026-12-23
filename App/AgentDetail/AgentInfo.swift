import RedcarModel
import SwiftUI

/// Everything about an agent that isn't the conversation. Shown in the inspector.
struct AgentInfo: View {
    let host: HostModel
    let agent: Agent
    let openTrigger: (Trigger.ID) -> Void
    let startOver: () -> Void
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
                if let place = agent.place { LabeledContent("Project", value: place.name) } else { Text("No project yet").foregroundStyle(.secondary) }
                if let reason = agent.projectReason {
                    Text("Redcar chose it. \(reason)").font(.callout).foregroundStyle(.secondary)
                }
                if agent.canStartOver { Button("Use Another Project…", action: startOver) }
                if let branch = agent.branch { LabeledContent("Branch", value: branch) }
                if let folder = agent.folder {
                    LabeledContent("Folder") { Text(folder).truncationMode(.head).lineLimit(2).help(folder) }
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
            Label("#\(String(pull.number)) \(pull.state.rawValue)", systemImage: "arrow.triangle.pull")
            if let checks = AgentRowWords.checks(pull) { Label(checks.capitalizedFirst, systemImage: look.symbol).foregroundStyle(look.color) }
            if let review = AgentRowWords.review(pull) { Label(review.capitalizedFirst, systemImage: reviewSymbol).foregroundStyle(Color.secondary) }
        }
        .labelStyle(.titleAndIcon)
    }

    private var look: (symbol: String, color: Color) {
        switch pull.checks {
        case .none, .running: ("circle.dotted", .secondary)
        case .passed: ("checkmark.circle.fill", .signalGreen)
        case .failed: ("exclamationmark.triangle.fill", .red)
        }
    }

    private var reviewSymbol: String {
        switch pull.review {
        case .none, .waiting: "clock"
        case .approved: "checkmark"
        case .changesRequested: "arrow.uturn.left"
        }
    }
}
