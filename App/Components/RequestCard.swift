import RedcarModel
import SwiftUI

/// The answerable card for a waiting agent. Used in the agent's detail, on Overview and in the menu bar.
/// It draws no background or agent name: whatever holds it does.
struct RequestCard: View {
    let host: HostModel
    let agent: Agent
    /// Off where the agent's message is on screen too, with the leftover words in it.
    var showsLeftover = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsLeftover, let leftover = host.leftovers[agent.id] { leftoverNote(leftover) }
            if let request = agent.request {
                RequestForm(host: host, agent: agent, request: request, answer: host.answer(to: request, of: agent.id))
                    // A new request starts clean.
                    .id(request.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.linkFolder, LinkFolder(agent, on: host))
    }

    private func leftoverNote(_ leftover: HostModel.Leftover) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Label(leftover.isUnconfirmed ? "Nobody can tell whether your answer arrived." : "This was answered or changed while you were writing.", systemImage: "info.circle")
                Text("You wrote: “\(leftover.words)” It’s kept \(leftover.isUnconfirmed ? "beside" : "in") the message box of this agent.")
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            CopyButton(text: leftover.words)
            Button("Dismiss", systemImage: "xmark") { host.leftovers[agent.id] = nil }
                .labelStyle(.iconOnly)
                .quietButton()
                .foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

/// How much room a card has, which decides what of it scrolls.
enum CardRoom {
    /// Whatever the card is in scrolls. Only very long parts scroll by themselves.
    case free
    /// All but the buttons scrolls.
    case limited
    /// Everything scrolls, the buttons too.
    case tight
}

extension EnvironmentValues {
    @Entry var cardRoom = CardRoom.free
    @Entry var isInMenuBar = false
}

/// One request being answered.
private struct RequestForm: View {
    let host: HostModel
    let agent: Agent
    let request: Agent.Request
    @Bindable var answer: AnswerModel
    @State private var standingAnswer: PendingAnswer?
    /// The field that is being written in: the question it answers, or `ownWords`.
    @FocusState private var writing: String?

    static let ownWords = "own words"

    struct PendingAnswer: Identifiable {
        var text: String
        var reply: Reply
        var id: String { text }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if request.isBeingChecked {
                Label("Checking whether you have a standing answer for this…", systemImage: "bolt")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Group {
                switch request.kind {
                case .start(let prompt):
                    StartRequest(host: host, agent: agent, prompt: prompt, place: $answer.place, send: send)
                case .place(let question):
                    PlaceRequest(host: host, agent: agent, question: question, place: $answer.place, send: send)
                case .questions(let questions):
                    QuestionsRequest(questions: questions, answers: $answer.choices, writing: $writing, send: send) { standingAnswer = PendingAnswer(text: $0, reply: $1) }
                case .permission(let permission):
                    PermissionRequest(permission: permission, reason: $answer.words, writing: $writing, send: send)
                case .plan(let plan):
                    PlanRequest(plan: plan, feedback: $answer.words, writing: $writing, send: send)
                case .message(let text):
                    MessageRequest(text: text, answer: $answer.words, writing: $writing, send: send) { standingAnswer = PendingAnswer(text: $0, reply: .text($0)) }
                }
            }
            .disabled(answer.isSending)
            if answer.isSending {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(answer.isUnsure ? Unconfirmed.title : "Sending…")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else if let problem = answer.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .preference(key: IsWriting.self, value: writing != nil)
        .sheet(item: $standingAnswer) { pending in
            StandingAnswerSheet(host: host, agent: agent, answer: pending.text, reply: pending.reply, card: answer)
        }
        .onAppear { answer.cards += 1 }
        .onDisappear { answer.cards -= 1 }
    }

    private func send(_ reply: Reply) { answer.send(reply, on: host) }
}

// MARK: - Kinds

private struct QuestionsRequest: View {
    let questions: [Agent.Question]
    @Binding var answers: QuestionAnswers
    let writing: FocusState<String?>.Binding
    let send: (Reply) -> Void
    let answerAlways: (String, Reply) -> Void

    var body: some View {
        RequestParts(writing: writing.wrappedValue) {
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
                            OptionRow(title: option.label, detail: option.detail, isChosen: answers.isChosen(option, for: question), allowsSeveral: question.allowsSeveral) {
                                answers.choose(option, for: question)
                            }
                        }
                    }
                    AnswerField(prompt: question.options.isEmpty ? "Your answer" : "Or in your own words", text: words(for: question), id: question.id, writing: writing, submit: submit)
                }
            }
        } actions: {
            RequestButtons {
                Button(questions.count > 1 ? "Send Answers" : "Send Answer", action: submit)
                    .primaryButton()
                    .sendShortcut(isOn: writing.wrappedValue != nil)
                    .disabled(reply == nil)
                Button("Always Answer Like This…") { if let reply { answerAlways(answers.inWords(questions), reply) } }
                    .disabled(reply == nil)
            }
        }
    }

    private var reply: Reply? { answers.complete(questions).map(Reply.answers) }

    private func submit() { if let reply { send(reply) } }

    private func words(for question: Agent.Question) -> Binding<String> {
        Binding { answers.words[question.text] ?? "" } set: { answers.write($0, for: question) }
    }
}

private struct OptionRow: View {
    let title: String
    let detail: String
    let isChosen: Bool
    var allowsSeveral = false
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if !detail.isEmpty {
                        Text(detail).font(.callout).foregroundStyle(.secondary)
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

extension Agent.Permission {
    /// About the commands and settings a project or branch brings along, asked before Claude Code starts there.
    /// After a no there is no Claude to tell, so what is written with it is read at the next start.
    var isForFolder: Bool { tool.hasSuffix("own Claude Code settings") }
}

private struct PermissionRequest: View {
    let permission: Agent.Permission
    @Binding var reason: String
    let writing: FocusState<String?>.Binding
    let send: (Reply) -> Void
    @State private var isDenying: Bool

    init(permission: Agent.Permission, reason: Binding<String>, writing: FocusState<String?>.Binding, send: @escaping (Reply) -> Void) {
        self.permission = permission
        _reason = reason
        self.writing = writing
        self.send = send
        _isDenying = State(initialValue: reason.wrappedValue.nilIfBlank != nil)
    }

    var body: some View {
        RequestParts(writing: writing.wrappedValue) {
            PermissionDetail(permission: permission)
            if isDenying {
                AnswerField(prompt: permission.isForFolder ? "Message for the next start (optional)" : "What should it do instead? (optional)", text: $reason, writing: writing, startsWriting: true) { send(.deny(reason: reason.nilIfBlank)) }
            }
        } actions: {
            if isDenying {
                RequestButtons {
                    Button("Deny") { send(.deny(reason: reason.nilIfBlank)) }
                        .primaryButton()
                    Button("Cancel") { isDenying = false }
                }
            } else {
                RequestButtons {
                    Button("Allow") { send(.allow) }
                        .primaryButton()
                    if permission.alwaysRule != nil {
                        Button("Always Allow") { send(.allowAlways) }
                    }
                    Button("Deny…") { isDenying = true }
                }
                if let rule = permission.alwaysRule {
                    Text("Always Allow covers \(PermissionRule.inWords(permission.alwaysRules ?? [rule]).showingHiddenCharacters).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(rule.showingHiddenCharacters)
                }
            }
        }
    }
}

/// A view of its own, so that a long change is read once and not again with every letter typed below it.
private struct PermissionDetail: View {
    let permission: Agent.Permission

    var body: some View {
        let detail = permission.detail.showingHiddenCharacters
        // A command is short enough to show whole. Changes and settings files may not be.
        let isLong = permission.diff != nil || detail.utf8.count > 600
        let pieces = ChangeText.pieces(of: detail, tool: permission.tool)
        HStack(alignment: .firstTextBaseline) {
            RequestText(permission.summary.showingHiddenCharacters)
            Spacer(minLength: 0)
            // Only one piece at a time can be selected.
            if pieces.count > 1 { CopyButton(text: permission.detail) }
        }
        if permission.detail.hasHiddenCharacters {
            Label("This contains hidden characters. They are shown as codes such as ⟨U+202E⟩.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        ReadingBox(maxHeight: isLong ? 300 : nil) { LongText(pieces: pieces).font(.callout.monospaced()) }
    }
}

private struct PlanRequest: View {
    let plan: String
    @Binding var feedback: String
    let writing: FocusState<String?>.Binding
    let send: (Reply) -> Void
    @State private var isAsking: Bool
    @State private var isReading = false

    init(plan: String, feedback: Binding<String>, writing: FocusState<String?>.Binding, send: @escaping (Reply) -> Void) {
        self.plan = plan
        _feedback = feedback
        self.writing = writing
        self.send = send
        _isAsking = State(initialValue: feedback.wrappedValue.nilIfBlank != nil)
    }

    var body: some View {
        RequestParts(writing: writing.wrappedValue) {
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
                AnswerField(prompt: "What should change?", text: $feedback, writing: writing, startsWriting: true) {
                    if let words = feedback.nilIfBlank { send(.deny(reason: words)) }
                }
            }
        } actions: {
            if isAsking {
                RequestButtons {
                    Button("Ask for Changes") { send(.deny(reason: feedback.nilIfBlank)) }
                        .primaryButton()
                        .disabled(feedback.nilIfBlank == nil)
                    Button("Cancel") { isAsking = false }
                }
            } else {
                RequestButtons {
                    Button("Approve Plan") { send(.allow) }
                        .primaryButton()
                    Button("Ask for Changes…") { isAsking = true }
                }
            }
        }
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
                        Button("Approve Plan") { approve(); dismiss() }.tint(.carRedFill)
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
    let writing: FocusState<String?>.Binding
    let send: (Reply) -> Void
    let answerAlways: (String) -> Void

    var body: some View {
        // The question is what the message ends with.
        RequestParts(writing: writing.wrappedValue, startsAtEnd: true) {
            ReadingBox(maxHeight: 180, startsAtEnd: true) { RequestMarkdown(text: text) }
            AnswerField(prompt: "Answer", text: $answer, writing: writing, submit: submit)
        } actions: {
            RequestButtons {
                Button("Send Answer", action: submit)
                    .primaryButton()
                    .sendShortcut(isOn: writing.wrappedValue != nil)
                    .disabled(answer.nilIfBlank == nil)
                Button("Always Answer Like This…") { if let words = answer.nilIfBlank { answerAlways(words) } }
                    .disabled(answer.nilIfBlank == nil)
            }
        }
    }

    private func submit() { if let words = answer.nilIfBlank { send(.text(words)) } }
}

private struct StartRequest: View {
    let host: HostModel
    let agent: Agent
    let prompt: String
    /// Somewhere else than it wants to start.
    @Binding var place: Place?
    let send: (Reply) -> Void
    @State private var isChoosing = false

    var body: some View {
        let another = place == agent.place ? nil : place
        RequestParts {
            VStack(alignment: .leading, spacing: 2) {
                RequestText(agent.place.map { "Wants to start in \($0.name)" } ?? "Wants to start")
                if let another {
                    Text("You chose \(another.name) instead.").font(.callout)
                } else if let reason = agent.projectReason {
                    Text("Redcar chose the project. \(reason)").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if case .repository(let name) = another ?? agent.place {
                    Text(another == nil ? "\(name) isn’t on \(host.here) yet, so it’s cloned first." : "\(PlaceWords.clonedIfMissing(here: host.here)).")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HowItWorks(agent: agent)
            }
            ReadingBox(maxHeight: 160) { LongText(pieces: ChangeText.pieces(of: prompt)).font(.callout) }
        } actions: {
            RequestButtons {
                Button(PlaceWords.start(in: another ?? agent.place, isMissing: another == nil)) { send(another.map(Reply.start) ?? .allow) }
                    .primaryButton()
                Button("Another Project…") { isChoosing = true }
                Button("Don’t Start") { send(.deny(reason: nil)) }
            }
        }
        .modifier(AnotherProject(host: host, agent: agent, isChoosing: $isChoosing, place: $place))
    }
}

private struct PlaceRequest: View {
    let host: HostModel
    let agent: Agent
    let question: Agent.PlaceQuestion
    @Binding var place: Place?
    let send: (Reply) -> Void
    @State private var isChoosing = false

    var body: some View {
        // With only one it is a matter of yes or no.
        let chosen = place ?? (question.suggestions.count == 1 ? question.suggestions[0].place : nil)
        RequestParts {
            VStack(alignment: .leading, spacing: 2) {
                RequestText(PlaceWords.whichProject)
                Text(question.why).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    OptionRow(title: row.place.name, detail: PlaceWords.detail(row, here: host.here), isChosen: row.place == chosen) { place = row.place }
                }
                Button { isChoosing = true } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "ellipsis.circle")
                        Text("Another Project…")
                    }
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .quietButton()
                .foregroundStyle(.tint)
            }
            HowItWorks(agent: agent)
            ReadingBox(maxHeight: 160) { LongText(pieces: ChangeText.pieces(of: question.prompt)).font(.callout) }
        } actions: {
            RequestButtons {
                Button(PlaceWords.start(in: chosen, isMissing: question.suggestions.contains { $0.place == chosen })) { if let chosen { send(.start(in: chosen)) } }
                    .primaryButton()
                    .disabled(chosen == nil)
                Button("Don’t Start") { send(.deny(reason: nil)) }
            }
        }
        .modifier(AnotherProject(host: host, agent: agent, isChoosing: $isChoosing, place: $place))
    }

    /// What Redcar suggests, and what was chosen beside that.
    private var rows: [Agent.PlaceQuestion.Suggestion] {
        guard let place, !question.suggestions.contains(where: { $0.place == place }) else { return question.suggestions }
        if case .repository = place { return question.suggestions + [.init(place, detail: PlaceWords.clonedIfMissing(here: host.here))] }
        return question.suggestions + [.init(place)]
    }
}

/// The chooser for a card. The menu bar's window closes as soon as something else is in front, so from there it leads to the agent.
private struct AnotherProject: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(ShellModel.self) private var shell
    @Environment(\.isInMenuBar) private var isInMenuBar
    let host: HostModel
    let agent: Agent
    @Binding var isChoosing: Bool
    @Binding var place: Place?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding { isChoosing && !isInMenuBar } set: { isChoosing = $0 }) {
                ProjectChooser(host: host) { chosen, _ in place = chosen }
            }
            .onChange(of: isChoosing) {
                guard isChoosing, isInMenuBar else { return }
                isChoosing = false
                app.open(agent.id, on: host.id)
                shell.showWindow()
            }
    }
}

private struct HowItWorks: View {
    let agent: Agent

    var body: some View {
        Text("\(AgentWords.model(agent.model)). \(AgentWords.permissionDetail(agent.permissionMode)).")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Pieces

/// What to read and fill in, then the buttons, which stay in view unless there is hardly any room.
private struct RequestParts<Content: View, Actions: View>: View {
    @Environment(\.cardRoom) private var room
    /// The field that must stay in view while it grows and the keyboard comes and goes.
    var writing: String?
    var startsAtEnd = false
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch room {
            case .free:
                content
                actions
            case .limited:
                scroll { content }
                actions
            case .tight:
                scroll {
                    content
                    actions
                }
            }
        }
    }

    private func scroll(@ViewBuilder _ parts: () -> some View) -> some View {
        let parts = parts()
        return ScrollViewReader { proxy in
            FittingScrollView(startsAtEnd: startsAtEnd, marksMore: writing == nil) { VStack(alignment: .leading, spacing: 12) { parts } }
                .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.contentSize.height, height: $0.containerSize.height) } action: { _, _ in
                    if let writing { proxy.scrollTo(writing) }
                }
        }
    }
}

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

private struct AnswerField: View {
    let prompt: String
    @Binding var text: String
    var id = RequestForm.ownWords
    let writing: FocusState<String?>.Binding
    var startsWriting = false
    let submit: () -> Void

    var body: some View {
        TextField(prompt, text: $text, prompt: Text(prompt), axis: .vertical)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...5)
            .focused(writing, equals: id)
            .onAppear { if startsWriting { writing.wrappedValue = id } }
            .onSubmit(submit)
            .id(id)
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
    @Environment(\.cardRoom) private var room
    /// Where the card itself doesn't scroll. Nil for what is never long.
    let maxHeight: CGFloat?
    var startsAtEnd = false
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if room == .free, let maxHeight {
                FittingScrollView(maxHeight: maxHeight, startsAtEnd: startsAtEnd) { content.padding(10) }
            } else {
                content.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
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

private extension View {
    /// Command-Return, only while someone writes in this card: there may be other cards, and the agent's message box uses it too.
    func sendShortcut(isOn: Bool) -> some View {
        keyboardShortcut(isOn ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
