import RedcarModel
import SwiftUI

/// The answerable card for a waiting agent. Used in the agent's detail, on Overview and in the menu bar.
/// It draws no background or agent name: whatever holds it does.
struct RequestCard: View {
    let host: HostModel
    let agent: Agent

    /// Words typed for a request that has since gone, kept so they aren't lost.
    @State private var leftover: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let leftover { leftoverNote(leftover) }
            if let request = agent.request {
                RequestForm(host: host, agent: agent, request: request) { leftover = $0 }
                    // A new request starts clean.
                    .id(request.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func leftoverNote(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Label("This was answered or changed while you were writing.", systemImage: "info.circle")
                Text("You wrote: “\(text)”")
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            CopyButton(text: text)
            Button("Dismiss", systemImage: "xmark") { leftover = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

/// One request being answered.
private struct RequestForm: View {
    let host: HostModel
    let agent: Agent
    let request: Agent.Request
    var onLeftover: (String) -> Void

    @State private var isSending = false
    @State private var problem: String?
    @State private var typed = ""
    @State private var standingAnswer: PendingAnswer?

    struct PendingAnswer: Identifiable {
        var text: String
        var reply: Reply
        var id: String { text }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                switch request.kind {
                case .start(let prompt):
                    StartRequest(agent: agent, prompt: prompt, send: send)
                case .questions(let questions):
                    QuestionsRequest(questions: questions, typed: $typed, send: send) { standingAnswer = PendingAnswer(text: $0, reply: $1) }
                case .permission(let permission):
                    PermissionRequest(permission: permission, reason: $typed, send: send)
                case .plan(let plan):
                    PlanRequest(plan: plan, feedback: $typed, send: send)
                case .message(let text):
                    MessageRequest(text: text, answer: $typed, send: send) { standingAnswer = PendingAnswer(text: $0, reply: .text($0)) }
                }
            }
            .disabled(isSending)
            if isSending {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Sending…")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .sheet(item: $standingAnswer) { answer in
            StandingAnswerSheet(host: host, agent: agent, answer: answer.text, reply: answer.reply) { typed = "" }
        }
        .onDisappear {
            // Gone without this form sending anything: someone else answered, or Claude moved on.
            let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            if !isSending, !words.isEmpty { onLeftover(words) }
        }
    }

    private func send(_ reply: Reply) {
        guard !isSending else { return }
        isSending = true
        problem = nil
        Task {
            do {
                _ = try await host.perform(.reply(agent.id, reply, requestID: request.id))
                typed = ""
                // Normally the request goes away now. If it doesn't, let the person try again.
                try? await Task.sleep(for: .seconds(3))
            } catch {
                problem = error.localizedDescription
            }
            isSending = false
        }
    }
}

// MARK: - Kinds

private struct QuestionsRequest: View {
    let questions: [Agent.Question]
    @Binding var typed: String
    let send: (Reply) -> Void
    let answerAlways: (String, Reply) -> Void

    @State private var answers = QuestionAnswers()

    var body: some View {
        ForEach(questions) { question in
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if questions.count > 1, !question.header.isEmpty {
                        Text(question.header).font(.caption).foregroundStyle(.secondary)
                    }
                    RequestText(question.text)
                    if question.allowsSeveral {
                        Text("Choose any that apply").font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(question.options) { option in
                        OptionRow(option: option, isChosen: answers.isChosen(option, for: question), allowsSeveral: question.allowsSeveral) {
                            answers.choose(option, for: question)
                        }
                    }
                }
                TextField(question.options.isEmpty ? "Your answer" : "Or in your own words", text: words(for: question), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)
            }
        }
        RequestButtons {
            Button(questions.count > 1 ? "Send Answers" : "Send Answer") { if let reply { send(reply) } }
                .buttonStyle(.borderedProminent)
                .disabled(reply == nil)
            Button("Always Answer Like This…") { if let reply { answerAlways(answers.inWords(questions), reply) } }
                .disabled(reply == nil)
        }
    }

    private var reply: Reply? { answers.complete(questions).map(Reply.answers) }

    private func words(for question: Agent.Question) -> Binding<String> {
        Binding {
            answers.words[question.text] ?? ""
        } set: {
            answers.write($0, for: question)
            typed = answers.words.values.filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
}

/// What has been chosen and typed so far.
struct QuestionAnswers: Equatable {
    private(set) var chosen: [String: [String]] = [:]
    private(set) var words: [String: String] = [:]

    func isChosen(_ option: Agent.Question.Option, for question: Agent.Question) -> Bool {
        chosen[question.text]?.contains(option.label) == true
    }

    mutating func choose(_ option: Agent.Question.Option, for question: Agent.Question) {
        guard question.allowsSeveral else {
            chosen[question.text] = [option.label]
            words[question.text] = nil
            return
        }
        if isChosen(option, for: question) {
            chosen[question.text]?.removeAll { $0 == option.label }
        } else {
            chosen[question.text, default: []].append(option.label)
        }
    }

    /// Own words replace a single choice, and add to several.
    mutating func write(_ text: String, for question: Agent.Question) {
        words[question.text] = text
        if !question.allowsSeveral, !text.isEmpty { chosen[question.text] = nil }
    }

    /// Answers by question, in the order the options are listed. Nil until every question has one.
    func complete(_ questions: [Agent.Question]) -> [String: [String]]? {
        var result: [String: [String]] = [:]
        for question in questions {
            var answer = question.options.map(\.label).filter { chosen[question.text]?.contains($0) == true }
            let own = (words[question.text] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { answer.append(own) }
            guard !answer.isEmpty else { return nil }
            result[question.text] = answer
        }
        return result
    }

    /// The answers as one piece of text, for a standing answer.
    func inWords(_ questions: [Agent.Question]) -> String {
        guard let answers = complete(questions) else { return "" }
        return questions.map { question in
            let answer = (answers[question.text] ?? []).joined(separator: ", ")
            return questions.count == 1 ? answer : "\(question.header.isEmpty ? question.text : question.header): \(answer)"
        }.joined(separator: "\n")
    }
}

private struct OptionRow: View {
    let option: Agent.Question.Option
    let isChosen: Bool
    let allowsSeveral: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                    if !option.detail.isEmpty {
                        Text(option.detail).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }

    private var symbol: String {
        switch (allowsSeveral, isChosen) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "square"
        case (false, true): "checkmark.circle.fill"
        case (false, false): "circle"
        }
    }
}

private struct PermissionRequest: View {
    let permission: Agent.Permission
    @Binding var reason: String
    let send: (Reply) -> Void
    @State private var isDenying = false

    var body: some View {
        RequestText("Wants to use \(permission.tool)")
        ReadingBox(maxHeight: 140) {
            Text(permission.detail)
                .font(.callout.monospaced())
                .textSelection(.enabled)
        }
        .accessibilityLabel("\(permission.tool): \(permission.detail)")
        if isDenying {
            ReasonField(prompt: "What should it do instead? (optional)", text: $reason) { send(.deny(reason: $0)) }
            RequestButtons {
                Button("Deny") { send(.deny(reason: reason.nilIfBlank)) }
                    .buttonStyle(.borderedProminent)
                Button("Cancel") { isDenying = false }
            }
        } else {
            RequestButtons {
                Button("Allow") { send(.allow) }
                    .buttonStyle(.borderedProminent)
                if permission.alwaysRule != nil {
                    Button("Always Allow") { send(.allowAlways) }
                }
                Button("Deny…") { isDenying = true }
            }
            if let rule = permission.alwaysRule {
                Text("Always Allow covers \(PermissionRule.inWords(rule)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(rule)
            }
        }
    }
}

private struct PlanRequest: View {
    let plan: String
    @Binding var feedback: String
    let send: (Reply) -> Void
    @State private var isAsking = false
    @State private var isReading = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            RequestText("Has a plan for you to approve")
            Spacer()
            Button("Read Full Size") { isReading = true }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .font(.callout)
        }
        ReadingBox(maxHeight: 240) { RequestMarkdown(text: plan) }
        if isAsking {
            ReasonField(prompt: "What should change?", text: $feedback) { if let words = $0 { send(.deny(reason: words)) } }
            RequestButtons {
                Button("Ask for Changes") { send(.deny(reason: feedback.nilIfBlank)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(feedback.nilIfBlank == nil)
                Button("Cancel") { isAsking = false }
            }
        } else {
            RequestButtons {
                Button("Approve Plan") { send(.allow) }
                    .buttonStyle(.borderedProminent)
                Button("Ask for Changes…") { isAsking = true }
            }
        }
        EmptyView()
            .sheet(isPresented: $isReading) { PlanSheet(plan: plan) { send(.allow) } }
    }
}

private struct PlanSheet: View {
    let plan: String
    let approve: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { RequestMarkdown(text: plan).readingColumn().padding(.vertical) }
                .navigationTitle("Plan")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Approve Plan") { approve(); dismiss() }
                    }
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 680, idealWidth: 760, minHeight: 520, idealHeight: 680)
        #endif
    }
}

private struct MessageRequest: View {
    let text: String
    @Binding var answer: String
    let send: (Reply) -> Void
    let answerAlways: (String) -> Void

    var body: some View {
        // The question is what the message ends with.
        ReadingBox(maxHeight: 180, startsAtEnd: true) { RequestMarkdown(text: text) }
        TextField("Answer", text: $answer, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...6)
            .onSubmit(submit)
        RequestButtons {
            Button("Send Answer", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(answer.nilIfBlank == nil)
            Button("Always Answer Like This…") { if let words = answer.nilIfBlank { answerAlways(words) } }
                .disabled(answer.nilIfBlank == nil)
        }
    }

    private func submit() { if let words = answer.nilIfBlank { send(.text(words)) } }
}

private struct StartRequest: View {
    let agent: Agent
    let prompt: String
    let send: (Reply) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            RequestText("Wants to start in \(agent.projectName)")
            Text("\(AgentWords.model(agent.model)), \(AgentWords.permissionDetail(agent.permissionMode).lowercasedFirst)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        ReadingBox(maxHeight: 160) {
            Text(prompt).font(.callout).textSelection(.enabled)
        }
        .accessibilityLabel("Prompt: \(prompt)")
        RequestButtons {
            Button("Start") { send(.allow) }
                .buttonStyle(.borderedProminent)
            Button("Don’t Start") { send(.deny(reason: nil)) }
        }
    }
}

// MARK: - Pieces

private struct RequestText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .fontWeight(.medium)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

private struct ReasonField: View {
    let prompt: String
    @Binding var text: String
    let submit: (String?) -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(prompt, text: $text, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...5)
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onSubmit { submit(text.nilIfBlank) }
    }
}

/// Buttons in a row, or in a column when they don't fit.
private struct RequestButtons<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 8) { content }
        }
        .buttonStyle(.bordered)
        .lineLimit(1)
    }
}

/// Something to read in full before deciding.
private struct ReadingBox<Content: View>: View {
    let maxHeight: CGFloat
    var startsAtEnd = false
    @ViewBuilder let content: Content

    var body: some View {
        FittingScrollView(maxHeight: maxHeight, startsAtEnd: startsAtEnd) { content.padding(10) }
            .background(.quietFill, in: .rect(cornerRadius: 8))
    }
}

/// Markdown read off the main actor.
private struct RequestMarkdown: View {
    let text: String
    @State private var blocks: [MarkdownBlock]?

    var body: some View {
        Group {
            if let blocks { MarkdownView(blocks: blocks) } else { Text(text) }
        }
        .task(id: text) { blocks = await Task.detached { [text] in MarkdownBlock.parse(text) }.value }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
