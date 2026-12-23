import RedcarModel
import SwiftUI

/// The "When" half of a trigger.
struct ConditionEditor: View {
    let host: HostModel
    /// The trigger being edited, so it isn't offered as its own source.
    let triggerID: Trigger.ID
    @Binding var parts: ConditionParts

    var body: some View {
        Section("When") {
            Picker("Watch for", selection: $parts.kind) {
                ForEach(ConditionParts.Kind.allCases) { Text($0.title).tag($0) }
            }
            switch parts.kind {
            case .jira: search("Jira search (JQL)", $parts.jiraQuery, example: "assignee = currentUser() AND status = \"In Progress\"")
            case .github: search("GitHub search", $parts.githubQuery, example: "is:pr is:open review-requested:@me")
            case .agent: agent
            case .schedule: schedule
            case .command: script
            }
        }
    }

    private func search(_ title: String, _ query: Binding<String>, example: String) -> some View {
        WideField(title, text: query, prompt: example, isCode: true) {
            if query.wrappedValue.withoutPadding.isEmpty {
                Text("The same search you can type on the \(parts.kind == .jira ? "Jira" : "GitHub") website.")
            } else {
                Text("\(parts.condition.sentence()). It fires once for each one that starts to match.")
            }
        }
    }

    @ViewBuilder private var agent: some View {
        Picker("What happens", selection: $parts.agent.moment) {
            Text("It asks me something").tag(Trigger.AgentCondition.Moment.asks)
            Text("It finishes").tag(Trigger.AgentCondition.Moment.finishes)
            Text("It fails").tag(Trigger.AgentCondition.Moment.fails)
        }
        Picker("Started by", selection: $parts.agent.fromTrigger) {
            Text("Anyone or anything").tag(Trigger.ID?.none)
            ForEach(sources) { Text($0.trigger.name).tag(Trigger.ID?.some($0.id)) }
            if let source = parts.agent.fromTrigger, !sources.contains(where: { $0.id == source }) {
                Text("A deleted trigger").tag(Trigger.ID?.some(source))
            }
        }
        WideField(aboutTitle, text: about, prompt: "Anything") {
            Text("Describe it in your own words. Claude decides whether it fits, and does nothing when it isn’t sure.")
        }
        if let example = parts.agent.example {
            LabeledContent {
                Button("Forget") { parts.agent.example = nil }
            } label: {
                Text("Always fits")
                Text("“\(example)”")
            }
        }
    }

    private var sources: [TriggerStatus] {
        host.state.triggers.filter { status in
            if case .startAgent = status.trigger.then { status.id != triggerID } else { false }
        }
    }

    private var aboutTitle: String {
        switch parts.agent.moment {
        case .asks: "Only when it asks"
        case .finishes: "Only when its answer is about"
        case .fails: "Only when the reason is"
        }
    }

    private var about: Binding<String> {
        Binding { parts.agent.about ?? "" } set: { parts.agent.about = $0.isEmpty ? nil : $0 }
    }

    @ViewBuilder private var schedule: some View {
        DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
        LabeledContent("Days") { WeekdayPicker(weekdays: $parts.schedule.weekdays) }
    }

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: parts.schedule.hour, minute: parts.schedule.minute)) ?? .now
        } set: {
            let time = Calendar.current.dateComponents([.hour, .minute], from: $0)
            parts.schedule.hour = time.hour ?? 0
            parts.schedule.minute = time.minute ?? 0
        }
    }

    @ViewBuilder private var script: some View {
        WideField("Shell script", text: $parts.script, prompt: "#!/bin/sh", isCode: true, isWhole: true) {
            Text("Print one JSON object per line with an id and a title, and if you have them url, details, or repo as owner/name for where to work. It fires once for each new id.")
        }
        Picker("Run it every", selection: $parts.everySeconds) {
            ForEach(intervals, id: \.self) { Text(Trigger.Condition.interval($0)).tag($0) }
        }
        Label("This script runs on \(host.state.host.name) as you, and can do anything you can. Read every line before you turn it on.", systemImage: "exclamationmark.shield")
            .font(.callout)
    }

    private var intervals: [Int] {
        Set([60, 300, 900, 1800, 3600, parts.everySeconds]).sorted()
    }
}

/// A form row for longer text: the title above, the text across the full width, a note below.
struct WideField<Note: View>: View {
    let title: String
    @Binding var text: String
    let prompt: String
    var isCode = false
    /// Never scrolls or cuts anything off.
    var isWhole = false
    @ViewBuilder let note: Note

    init(_ title: String, text: Binding<String>, prompt: String, isCode: Bool = false, isWhole: Bool = false, @ViewBuilder note: () -> Note) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.isCode = isCode
        self.isWhole = isWhole
        self.note = note()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).accessibilityHidden(true)
            TextField(title, text: $text, prompt: Text(verbatim: prompt), axis: .vertical)
                .labelsHidden()
                .lineLimit(isWhole ? 3...10_000 : 1...12)
                .fontDesign(isCode ? .monospaced : .default)
                .autocorrectionDisabled(isCode)
                #if os(iOS)
                .textInputAutocapitalization(isCode ? .never : .sentences)
                #else
                .textFieldStyle(.roundedBorder)
                #endif
                .multilineTextAlignment(.leading)
            note
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
