import RedcarModel
import SwiftUI

/// What the trigger sheet is open for.
struct TriggerEditing: Identifiable {
    let id = UUID()
    let host: HostModel
    var draft: TriggerDraft
    var isNew: Bool
}

/// Shows exactly what a trigger will do, lets the user change it, then turns it on.
struct TriggerEditor: View {
    let host: HostModel
    let isNew: Bool

    @Environment(\.dismiss) private var dismiss
    private let original: Trigger
    /// Asked for at the top, because nothing can happen without it.
    private let needsProject: Bool

    @State private var name: String
    @State private var when: ConditionParts
    @State private var then: ActionParts
    @State private var notes: [String]
    @State private var change = ""
    @State private var changing: Task<Void, Never>?
    @State private var saving: Task<Void, Never>?
    /// The connection went, and nobody knows yet whether it was saved.
    @State private var isUnsure = false
    @State private var problem: String?
    @State private var isDiscarding = false

    init(_ editing: TriggerEditing) {
        host = editing.host
        isNew = editing.isNew
        let trigger = editing.draft.trigger
        original = trigger
        _name = State(initialValue: trigger.name)
        _when = State(initialValue: ConditionParts(trigger.when))
        _then = State(initialValue: ActionParts(trigger.then, settings: editing.host.state.settings))
        _notes = State(initialValue: editing.draft.notes)
        needsProject = if case .startAgent(let plan) = trigger.then { plan.projectPath.isEmpty && !trigger.findsProject } else { false }
    }

    var body: some View {
        NavigationStack {
            Form {
                overview
                DryRun(host: host, trigger: trigger, title: isOnAlready ? "Once you save" : "If you turn it on now")
                ConditionEditor(host: host, triggerID: original.id, parts: $when)
                ActionEditor(host: host, condition: when.kind, parts: $then, hidesProject: needsProject)
                Section {
                    LabeledContent("Name") {
                        TextField("Name", text: $name, prompt: Text("Optional"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                    }
                }
                #if os(iOS)
                if let secondary { Section { secondary.frame(maxWidth: .infinity) } }
                #endif
            }
            .formStyle(.grouped)
            .disabled(saving != nil)
            .navigationTitle(isNew ? "New Trigger" : "Edit Trigger")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { buttons }
        }
        .onChange(of: when.kind) {
            if when.kind != .agent, then.kind == .reply { then.kind = .notify }
        }
        .interactiveDismissDisabled(losesWork)
        .confirmationDialog(isNew ? "Discard this trigger?" : "Discard your changes?", isPresented: $isDiscarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .onDisappear {
            changing?.cancel()
            saving?.cancel()
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 480, idealHeight: 720)
        #else
        .presentationSizing(.page)
        #endif
    }

    /// What is in the form now.
    private var trigger: Trigger {
        var trigger = original
        trigger.when = when.condition
        trigger.then = then.action
        let sentence = trigger.when.sentence(among: host.state.triggers)
        trigger.name = name.withoutPadding.isEmpty ? sentence : name.withoutPadding
        return trigger
    }

    /// Closing now would throw away edits, or a trigger Claude just wrote.
    private var losesWork: Bool {
        let isEdited = when.condition != original.when || then.action != original.then || name.withoutPadding != original.name
        return isEdited || (isNew && !original.name.isEmpty)
    }

    // MARK: Overview

    @ViewBuilder private var overview: some View {
        Section {
            Text(trigger.sentence(among: host.state.triggers))
                .font(.title3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.vertical, 4)
            ForEach(notes, id: \.self) { note in
                Label(note, systemImage: "text.bubble").foregroundStyle(.secondary)
            }
            if needsProject, then.kind == .startAgent {
                VStack(alignment: .leading, spacing: 4) {
                    ProjectPicker(host: host, path: $then.plan.projectPath)
                    if then.plan.projectPath.isEmpty {
                        Text("The agent needs a project to work in before this can be turned on.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let obstacle {
                Label(obstacle, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if isUnsure {
                Label("\(Unconfirmed.title). Redcar asks \(host.state.host.name) as soon as it is back.", systemImage: "questionmark.circle")
            } else if let problem {
                ProblemLabel(problem)
            }
            refine
        }
    }

    @ViewBuilder private var refine: some View {
        if changing != nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Claude is changing it…").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { changing?.cancel(); changing = nil }
            }
        } else {
            SentenceField(prompt: "Ask for a change in your own words", label: "Ask for a change", text: $change, submit: revise)
        }
    }

    private func revise() {
        let sentence = change.withoutPadding
        guard !sentence.isEmpty else { return }
        problem = nil
        changing = Task {
            do {
                let result = try await host.perform(.draftTrigger(sentence, revising: trigger))
                guard !Task.isCancelled else { return }
                if case .draft(let draft) = result {
                    name = draft.trigger.name
                    when = ConditionParts(draft.trigger.when)
                    then = ActionParts(draft.trigger.then, settings: host.state.settings)
                    notes = draft.notes
                    change = ""
                }
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            changing = nil
        }
    }

    // MARK: Buttons

    @ToolbarContentBuilder private var buttons: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
                if losesWork { isDiscarding = true } else { dismiss() }
            }
        }
        #if os(macOS)
        if let secondary { ToolbarItem(placement: .automatic) { secondary } }
        #endif
        ToolbarItem(placement: .confirmationAction) {
            Button(isOnAlready ? "Save" : "Turn On") { save(turnedOn: true) }
                .tint(.carRedFill)
                .disabled(obstacle != nil || saving != nil || changing != nil)
                .help(obstacle ?? "")
                .accessibilityHint(obstacle ?? "")
        }
    }

    private var obstacle: String? { trigger.missing ?? trigger.needsItsMac(host) }

    private var isOnAlready: Bool { !isNew && original.isOn }

    private var secondary: (some View)? {
        isOnAlready ? nil : Button(isNew ? "Save Turned Off" : "Save") { save(turnedOn: false) }
            .disabled(saving != nil || changing != nil)
    }

    private func save(turnedOn: Bool) {
        var trigger = trigger
        trigger.isOn = turnedOn
        problem = nil
        saving = Task {
            do {
                _ = try await host.perform(.saveTrigger(trigger)) { isUnsure = true }
                // By now this may be closed and another one open.
                if !Task.isCancelled { dismiss() }
            } catch is UnconfirmedError {
                problem = "The connection was lost, and nobody can tell whether this was saved. Save it again to be sure."
            } catch {
                problem = error.localizedDescription
            }
            isUnsure = false
            saving = nil
        }
    }
}

/// A sentence for Claude, with a send button. Return sends it.
struct SentenceField: View {
    let prompt: String
    let label: String
    @Binding var text: String
    let submit: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(label, text: $text, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .multilineTextAlignment(.leading)
                .onSubmit(submit)
                #if os(iOS)
                .submitLabel(.send)
                .onChange(of: text) { old, new in
                    // On iOS, Return in a field that can grow types a line break instead of submitting.
                    guard new == old + "\n" else { return }
                    text = old
                    submit()
                }
                #endif
            Button(action: submit) {
                Label("Send to Claude", systemImage: "arrow.up.circle.fill")
                    .labelStyle(.iconOnly)
                    .font(.title2)
            }
            .quietButton()
            .reachingOut()
            .foregroundStyle(text.withoutPadding.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.carRed))
            .disabled(text.withoutPadding.isEmpty)
            .help("Send to Claude")
        }
    }
}
