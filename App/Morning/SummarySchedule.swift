import RedcarModel
import SwiftUI

/// When the summary is written. It is an ordinary trigger, so changing it opens the trigger.
struct SummarySchedule: View {
    let host: HostModel
    @State private var editing: TriggerEditing?

    private var status: TriggerStatus? {
        let all = host.state.triggers.filter { $0.trigger.then == .morningSummary }
        return all.first(where: \.trigger.isOn) ?? all.first
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { words.fixedSize(); button }
            VStack(alignment: .leading, spacing: 8) { words; button }
        }
        .sheet(item: $editing) { TriggerEditor($0, host: host) }
    }

    private var words: some View {
        Label(sentence, systemImage: "clock").foregroundStyle(.secondary)
    }

    private var sentence: String {
        guard let status, status.trigger.isOn else { return "No summary is scheduled." }
        guard case .schedule(let schedule) = status.trigger.when else { return status.trigger.sentence(among: host.state.triggers) }
        return "Written \(schedule.sentence.prefix(1).lowercased() + schedule.sentence.dropFirst())."
    }

    @ViewBuilder private var button: some View {
        if let status {
            Button(status.trigger.isOn ? "Change…" : "Schedule It…") {
                editing = TriggerEditing(draft: TriggerDraft(trigger: status.trigger), isNew: false)
            }
        } else {
            Button("Schedule It…") {
                let trigger = Trigger(name: "Morning summary", when: .schedule(.init(hour: 8, minute: 30)), then: .morningSummary)
                editing = TriggerEditing(draft: TriggerDraft(trigger: trigger), isNew: true)
            }
        }
    }
}
