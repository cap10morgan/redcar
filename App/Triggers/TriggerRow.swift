import RedcarModel
import SwiftUI

/// One trigger in the list: its name, what it does as a sentence, and how it is doing.
struct TriggerRow: View {
    let host: HostModel
    let status: TriggerStatus
    let edit: (TriggerEditing) -> Void

    @State private var isChecking = false
    @State private var isDeleting = false

    private var trigger: Trigger { status.trigger }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button { edit(TriggerEditing(draft: TriggerDraft(trigger: trigger), isNew: false)) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(trigger.name).font(.headline)
                    Text(trigger.sentence(among: host.state.triggers))
                        .lineLimit(4)
                    if let problem = status.problem, trigger.isOn {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .symbolRenderingMode(.multicolor)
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

            Toggle("On", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("\(trigger.name), on")
            Menu {
                actions
            } label: {
                Label("Actions for \(trigger.name)", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 24, minHeight: 28)
                    .contentShape(.rect)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contextMenu { actions }
        .confirmationDialog("Delete “\(trigger.name)”?", isPresented: $isDeleting) {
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

    @ViewBuilder private var actions: some View {
        if canCheck { Button("Check Now", systemImage: "arrow.clockwise", action: checkNow).disabled(isChecking) }
        Button("Edit…", systemImage: "pencil") { edit(TriggerEditing(draft: TriggerDraft(trigger: trigger), isNew: false)) }
        Button("Duplicate…", systemImage: "plus.square.on.square") {
            let copy = Trigger(name: "\(trigger.name) copy", when: trigger.when, then: trigger.then)
            edit(TriggerEditing(draft: TriggerDraft(trigger: copy), isNew: true))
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
                edit(TriggerEditing(draft: TriggerDraft(trigger: trigger), isNew: false))
            } else {
                host.run(.saveTrigger(changed))
            }
        }
    }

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
        if let fired = status.lastFired { facts.append("Last fired \(fired.ago)") } else if trigger.isOn { facts.append("Hasn’t fired yet") }
        if trigger.isOn {
            if case .schedule = trigger.when {
                if let next = status.nextCheck { facts.append("Runs \(next.dayAndTime)") }
            } else if status.problem == nil, let count = status.matchCount {
                facts.append("\(count == 0 ? "Nothing matches" : count == 1 ? "1 match" : "\(count) matches") now")
            }
        }
        return facts.joined(separator: " · ")
    }
}
