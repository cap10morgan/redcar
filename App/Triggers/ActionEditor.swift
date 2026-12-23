import RedcarModel
import SwiftUI

/// The "Do" half of a trigger.
struct ActionEditor: View {
    let host: HostModel
    let condition: ConditionParts.Kind
    @Binding var parts: ActionParts

    var body: some View {
        Section("Do") {
            Picker("What to do", selection: $parts.kind) {
                ForEach(ActionParts.Kind.allCases) { kind in
                    // Only an agent's question can be answered.
                    if kind != .reply || condition == .agent || parts.kind == .reply { Text(kind.title).tag(kind) }
                }
            }
            switch parts.kind {
            case .startAgent: agent
            case .reply:
                WideField("Answer", text: $parts.reply, prompt: "Post the six most important as concise questions.") {
                    Text("Sent word for word. \(Trigger.answersOnce)")
                }
            case .notify:
                WideField("Message", text: $parts.notice, prompt: "Checks failed on {{title}}") { details($parts.notice) }
            case .morningSummary:
                Text("Claude gathers your agents, GitHub and Jira into one page for standup.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var agent: some View {
        WideField("What to tell the agent", text: $parts.plan.prompt, prompt: "Review {{url}}. Ask me what to do with the findings.") { details($parts.plan.prompt) }
        if [.github, .command].contains(condition) {
            Toggle(isOn: Binding { parts.plan.goesToAuthor && !parts.plan.asksFirst } set: { parts.plan.goesToAuthor = $0 }) {
                Text("Tell the agent that made the pull request")
                Text(parts.plan.asksFirst ? "Not with “Ask me first”, because an agent that carries on doesn’t ask."
                    : "It carries on in the same conversation, with the model and permissions it has. A new agent starts only if there is none, and the settings below are for that one.")
            }
            .disabled(parts.plan.asksFirst)
        }
        VStack(alignment: .leading, spacing: 4) {
            ProjectPicker(host: host, path: $parts.plan.projectPath, canBeFound: true)
            if let note = PlaceWords.note(on: parts.plan, condition, here: host.here) {
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        ModelField(model: $parts.plan.model)
        EffortField(effort: $parts.plan.effort)
        PermissionModeField(mode: $parts.plan.permissionMode)
        Toggle(isOn: $parts.plan.usesWorktree) {
            Text("Own worktree")
            Text("Works in a separate folder on a new branch, so agents don’t collide.")
        }
        Toggle(isOn: $parts.plan.asksFirst) {
            Text("Ask me first")
            Text("The agent waits for your yes before it starts.")
        }
    }

    /// The details of what matched that can be filled in.
    @ViewBuilder private func details(_ text: Binding<String>) -> some View {
        let names: [(String, String)] = switch condition {
        case .jira: [("Title", "title"), ("Address", "url"), ("Issue key", "key"), ("Description", "details")]
        case .github: [("Title", "title"), ("Address", "url"), ("Repository", "repo"), ("Number", "number"), ("Author", "author"), ("Description", "details")]
        case .agent: [("Title", "title"), ("What it said", "details")]
        case .schedule: []
        case .command: [("Title", "title"), ("Address", "url"), ("Details", "details")]
        }
        if !names.isEmpty {
            Menu("Insert a Detail") {
                ForEach(names, id: \.1) { name, key in
                    Button(name) {
                        let gap = text.wrappedValue.isEmpty || text.wrappedValue.last?.isWhitespace == true ? "" : " "
                        text.wrappedValue += "\(gap){{\(key)}}"
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}
