import RedcarModel
import SwiftUI

/// Turns the answer the user is about to give into a trigger that always gives it.
struct StandingAnswerSheet: View {
    let host: HostModel
    let agent: Agent
    let answer: String
    /// What to send now, when it is more than the words in `answer`.
    var reply: Reply?
    /// The card it was typed on. Without one it is the agent's message.
    var card: AnswerModel?

    @Environment(\.dismiss) private var dismiss
    /// Claude's draft: the fields the sheet doesn't show stay as it wrote them.
    @State private var draft: Trigger?
    @State private var about = ""
    @State private var text: String
    @State private var onlySameTrigger = true
    @State private var isDrafting = true
    /// Why Claude's description is missing.
    @State private var draftProblem: String?
    @State private var saving: Task<Void, Never>?
    /// The connection went, and nobody knows yet whether it was saved.
    @State private var isUnsure = false
    @State private var hasSaved = false
    @State private var problem: String?
    /// The question being answered when the sheet opened.
    @State private var request: Agent.Request?

    init(host: HostModel, agent: Agent, answer: String, reply: Reply? = nil, card: AnswerModel? = nil) {
        self.host = host
        self.agent = agent
        self.answer = answer
        self.reply = reply
        self.card = card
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
                        TextField("What the question is about", text: $about, prompt: Text("For example: what to do after a review"), axis: .vertical)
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
                        Label(draftProblem, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    LabeledField("Answer") {
                        TextField("Answer", text: $text, axis: .vertical).lineLimit(1...6)
                    }
                    if let trigger = sameTrigger {
                        Picker(selection: $onlySameTrigger) {
                            Text("This trigger’s agents").tag(true)
                            Text("Any agent").tag(false)
                        } label: {
                            Text("Applies to")
                            if onlySameTrigger { Text(trigger.name) }
                        }
                    }
                } footer: {
                    Text("""
                        Saving also sends this answer now. Claude compares later questions with the description and asks you when it isn’t sure. You can change this in Triggers.

                        \(Trigger.asksYouFirst) \(Trigger.answersOnce)
                        """)
                }
                if isUnsure || card?.isUnsure == true {
                    Section {
                        Label(hasSaved ? "Saved for next time. \(Unconfirmed.title)." : "\(Unconfirmed.title).", systemImage: "questionmark.circle")
                    }
                } else if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Always Answer")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(hasSaved ? "Close" : "Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving != nil ? "Saving…" : saveTitle, action: save)
                        .tint(.carRedFill)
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
        .onDisappear { saving?.cancel() }
    }

    /// An iPhone has no room for more beside the title.
    private var saveTitle: String {
        #if os(macOS)
        "Save and Answer"
        #else
        "Save"
        #endif
    }

    private var sentence: some View {
        let question = coversOnlyThis ? Text("exactly this again").fontWeight(.semibold) : part(about, placeholder: "…", isQuestion: true)
        return Text("When an agent asks \(question), answer \(part(text, placeholder: "…")).")
            .font(.title3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("When an agent asks \(coversOnlyThis ? "exactly this again" : about.trimmed), answer \(text.trimmed)")
    }

    /// Without a description, the answer is for the same question in the same words.
    private var coversOnlyThis: Bool {
        guard about.trimmed.isEmpty, case .agent(let condition)? = draft?.when else { return false }
        return condition.example != nil
    }

    private func part(_ text: String, placeholder: String, isQuestion: Bool = false) -> Text {
        let words = text.trimmed
        guard !words.isEmpty else { return Text(placeholder).foregroundStyle(.tertiary) }
        return Text(isQuestion ? Trigger.AgentCondition.asked(words) : "“\(words)”").fontWeight(.semibold)
    }

    private var sameTrigger: (id: Trigger.ID, name: String)? {
        if case .trigger(let id, let name, _, _) = agent.reason { (id, name) } else { nil }
    }

    private var canSave: Bool { trigger != nil && saving == nil && !hasSaved }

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
            if condition.about == nil { draftProblem = written.notes.joined(separator: " ") }
        } catch is CancellationError {
            return
        } catch {
            draftProblem = "Claude couldn’t describe the question, so write it yourself. \(error.localizedDescription)"
        }
        isDrafting = false
    }

    private func save() {
        guard canSave, let trigger else { return }
        problem = nil
        saving = Task {
            defer { saving = nil }
            do {
                defer { isUnsure = false }
                _ = try await host.perform(.saveTrigger(trigger)) { isUnsure = true }
                // Closed while nobody knew: then the answer is still theirs to give.
                if Task.isCancelled { return }
                hasSaved = true
            } catch is UnconfirmedError {
                // Saved a second time it must be the same one.
                draft = trigger
                problem = "The connection was lost, and nobody can tell whether this was saved. Save it again to be sure."
                return
            } catch {
                problem = error.localizedDescription
                return
            }
            guard let card else {
                // Sent like any other message, which says how it goes.
                let message = host.message(to: agent.id)
                message.draft.text = text.trimmed
                message.send(answering: request?.id, on: host)
                return dismiss()
            }
            do {
                try await card.sendNow(text.trimmed == answer.trimmed ? reply ?? .text(answer) : .text(text.trimmed), on: host)
                if !Task.isCancelled { dismiss() }
            } catch {
                problem = "Saved for next time, but this answer wasn’t sent. \(error.localizedDescription)"
                if Task.isCancelled { card.tell(error, on: host) }
            }
        }
    }

    private var trigger: Trigger? {
        Trigger.standingAnswer(text, about: about, draft: draft, question: request?.summary, from: onlySameTrigger ? sameTrigger?.id : nil)
    }
}

extension Trigger {
    /// Always gives this answer. Nil if it isn't clear to what: without a description, that takes the example in Claude's draft.
    static func standingAnswer(_ answer: String, about: String, draft: Trigger?, question: String?, from source: Trigger.ID?) -> Trigger? {
        let answer = answer.trimmed, about = about.trimmed
        var trigger = draft ?? Trigger(name: "", when: .agent(.init(moment: .asks)), then: .reply(text: ""))
        var condition = Trigger.AgentCondition(moment: .asks)
        if case .agent(let written) = trigger.when { condition = written }
        guard !answer.isEmpty, !about.isEmpty || condition.example != nil else { return nil }
        condition.moment = .asks
        condition.about = about.isEmpty ? nil : about
        condition.example = condition.example ?? question
        condition.fromTrigger = source
        trigger.when = .agent(condition)
        trigger.then = .reply(text: answer)
        trigger.isOn = true
        if trigger.name.trimmed.isEmpty { trigger.name = String(about.prefix(60)) }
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
