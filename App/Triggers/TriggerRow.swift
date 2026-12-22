import RedcarModel
import SwiftUI

/// One trigger in the list: its name, what it does as a sentence, and how it is doing.
struct TriggerRow: View {
    let host: HostModel
    let status: TriggerStatus

    @Environment(ShellModel.self) private var shell
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isChecking = false
    @State private var isDeleting = false

    private var trigger: Trigger { status.trigger }

    var body: some View {
        // Side by side until the text is so large that it needs the whole width.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            words
            HStack(spacing: 12) { controls }
        }
        .padding(.vertical, 4)
        .contextMenu { actions }
        .confirmationDialog("Delete “\(trigger.name)”?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { host.run(.deleteTrigger(trigger.id)) }
        } message: {
            Text("Agents it already started carry on.")
        }
        #if os(iOS)
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { isDeleting = true }
            if canCheck { Button("Check Now", systemImage: "arrow.clockwise", action: checkNow) }
        }
        #endif
    }

    private var words: some View {
        Button { edit() } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(trigger.name).font(.headline)
                Text(trigger.sentence(among: host.state.triggers))
                    .lineLimit(4)
                if let problem = status.problem, trigger.isOn {
                    ProblemLabel(problem)
                        .font(.callout)
                }
                TimelineView(.everyMinute) { _ in
                    Text(footnote).font(.callout).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edits the trigger")
    }

    @ViewBuilder private var controls: some View {
        Toggle("On", isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityLabel(trigger.name)
        Menu {
            actions
        } label: {
            Label("Actions for \(trigger.name)", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(minWidth: 24, minHeight: 28)
                .contentShape(.rect)
                .fingerSized()
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .reachingOut()
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var actions: some View {
        if canCheck { Button("Check Now", systemImage: "arrow.clockwise", action: checkNow).disabled(isChecking) }
        Button("Edit…", systemImage: "pencil") { edit() }
        Button("Duplicate…", systemImage: "plus.square.on.square") {
            let copy = Trigger(name: "\(trigger.name) copy", when: trigger.when, then: trigger.then)
            shell.editing = TriggerEditing(host: host, draft: TriggerDraft(trigger: copy), isNew: true)
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { isDeleting = true }
    }

    private var isOn: Binding<Bool> {
        Binding { trigger.isOn } set: { isOn in
            var changed = trigger
            changed.isOn = isOn
            if isOn, changed.missing != nil {
                // Something is needed first: ask for it instead of failing.
                edit()
            } else {
                host.run(.saveTrigger(changed))
            }
        }
    }

    private func edit() { shell.editing = TriggerEditing(host: host, draft: TriggerDraft(trigger: trigger), isNew: false) }

    /// Only things Redcar goes and looks at can be checked, and only while they are on.
    private var canCheck: Bool {
        guard trigger.isOn else { return false }
        return switch trigger.when {
        case .jira, .github, .command: true
        case .agent, .schedule: false
        }
    }

    private func checkNow() {
        isChecking = true
        Task {
            await host.attempt(.checkTriggerNow(trigger.id))
            isChecking = false
        }
    }

    private var footnote: String {
        if isChecking { return "Checking…" }
        var facts: [String] = []
        if !trigger.isOn { facts.append("Off") }
        if let fired = status.lastFired { facts.append("Last fired \(TimeWords.ago(fired))") } else if trigger.isOn { facts.append("Hasn’t fired yet") }
        if trigger.isOn {
            if case .schedule = trigger.when {
                if let next = status.nextCheck { facts.append("Runs \(TimeWords.soon(next))") }
            } else if status.problem == nil, let count = status.matchCount {
                facts.append("\(count == 0 ? "Nothing matches" : count == 1 ? "1 match" : "\(count) matches") now")
            }
        }
        return facts.joined(separator: " · ")
    }
}
