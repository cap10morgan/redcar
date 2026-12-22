import RedcarModel
import SwiftUI

/// Turns the answer the user is about to give into a trigger that always gives it.
struct StandingAnswerSheet: View {
    let host: HostModel
    let agent: Agent
    let answer: String
    /// What to send now, when it is more than the words in `answer`.
    var reply: Reply?
    var onSent: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    /// Claude's draft: the fields the sheet doesn't show stay as it wrote them.
    @State private var draft: Trigger?
    @State private var about = ""
    @State private var text: String
    @State private var onlySameTrigger = true
    @State private var isDrafting = true
    @State private var draftProblem: String?
    @State private var isSaving = false
    @State private var hasSaved = false
    @State private var problem: String?
    /// The question being answered when the sheet opened.
    @State private var request: Agent.Request?

    init(host: HostModel, agent: Agent, answer: String, reply: Reply? = nil, onSent: @escaping () -> Void = {}) {
        self.host = host
        self.agent = agent
        self.answer = answer
        self.reply = reply
        self.onSent = onSent
        _text = State(initialValue: answer)
        _request = State(initialValue: agent.request)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    sentence
                }
                Section {
                    LabeledField("When an agent asks") {
                        TextField("What the question is about", text: $about, prompt: Text("What to do after a review"), axis: .vertical)
                            .lineLimit(1...5)
                    }
                    if isDrafting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Claude is describing the question…")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    } else if let draftProblem {
                        Label("Claude couldn’t describe the question, so write it yourself. \(draftProblem)", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    LabeledField("Answer") {
                        TextField("Answer", text: $text, axis: .vertical).lineLimit(1...6)
                    }
                    if let trigger = sameTrigger {
                        Picker("Applies to", selection: $onlySameTrigger) {
                            Text("Agents started by “\(trigger.name)”").tag(true)
                            Text("Any agent").tag(false)
                        }
                    }
                } footer: {
                    Text("Claude compares each new question with this description. If it isn’t sure, it asks you. You can change this or turn it off in Triggers.")
                }
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Always Answer Like This")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(hasSaved ? "Close" : "Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save and Answer", action: save)
                        .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 470)
        #else
        .presentationDetents([.large])
        #endif
        .task { await describe() }
    }

    private var sentence: some View {
        Text("When an agent asks \(part(about, placeholder: "…", isQuestion: true)), answer \(part(text, placeholder: "…")).")
            .font(.title3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("When an agent asks \(about.trimmed), answer \(text.trimmed)")
    }

    private func part(_ text: String, placeholder: String, isQuestion: Bool = false) -> Text {
        let words = text.trimmed
        guard !words.isEmpty else { return Text(placeholder).foregroundStyle(.tertiary) }
        return Text(isQuestion ? words.prefix(1).lowercased() + words.dropFirst() : "“\(words)”").fontWeight(.semibold)
    }

    private var sameTrigger: (id: Trigger.ID, name: String)? {
        if case .trigger(let id, let name, _, _) = agent.reason { (id, name) } else { nil }
    }

    private var canSave: Bool { !about.trimmed.isEmpty && !text.trimmed.isEmpty && !isSaving && !hasSaved }

    private func describe() async {
        guard draft == nil, draftProblem == nil else { return }
        do {
            let result = try await host.perform(.draftStandingAnswer(agent.id, answer: answer))
            guard case .draft(let written) = result, case .agent(let condition) = written.trigger.when else {
                throw HostError("It wrote something else.")
            }
            draft = written.trigger
            // Someone who has started writing knows better.
            if about.isEmpty { about = condition.about ?? "" }
        } catch is CancellationError {
            return
        } catch {
            draftProblem = error.localizedDescription
        }
        isDrafting = false
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        problem = nil
        Task {
            defer { isSaving = false }
            do {
                _ = try await host.perform(.saveTrigger(trigger))
                hasSaved = true
            } catch {
                problem = error.localizedDescription
                return
            }
            do {
                let sent = text.trimmed == answer.trimmed ? reply ?? .text(answer) : .text(text.trimmed)
                _ = try await host.perform(.reply(agent.id, sent, requestID: request?.id))
                onSent()
                dismiss()
            } catch {
                problem = "Saved for next time, but this answer wasn’t sent. \(error.localizedDescription)"
            }
        }
    }

    private var trigger: Trigger {
        var trigger = draft ?? Trigger(name: "", when: .agent(.init(moment: .asks)), then: .reply(text: ""))
        var condition = Trigger.AgentCondition(moment: .asks)
        if case .agent(let written) = trigger.when { condition = written }
        condition.moment = .asks
        condition.about = about.trimmed
        condition.example = condition.example ?? request?.summary
        condition.fromTrigger = onlySameTrigger ? sameTrigger?.id : nil
        trigger.when = .agent(condition)
        trigger.then = .reply(text: text.trimmed)
        trigger.isOn = true
        if trigger.name.trimmed.isEmpty { trigger.name = String(about.trimmed.prefix(60)) }
        return trigger
    }
}

/// A form row with its name above the field, so long text has room.
private struct LabeledField<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content.textFieldStyle(.plain).labelsHidden()
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
