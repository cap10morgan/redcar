import RedcarModel
import SwiftUI

/// What the agent changed, file by file, with room for comments.
struct ChangesView: View {
    let host: HostModel
    let agent: Agent
    let model: ChangesModel
    @Binding var draft: AgentDraft
    var ship: () -> Void

    @State private var width: CGFloat = 0
    @State private var position = ScrollPosition(idType: String.self)
    @State private var isCommenting = false
    @State private var editorHeight: CGFloat = 0
    /// The file last chosen in the list.
    @State private var selected: String?

    private struct LoadKey: Equatable {
        var scope: Changes.Scope
        var count: Agent.ChangeCount?
        var state: Agent.State
    }

    private var isWide: Bool { width >= 780 }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .task(id: LoadKey(scope: model.scope, count: agent.changes, state: agent.state)) { await model.load(agent.id, from: host) }
    }

    // MARK: Bar

    private var bar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                scopePicker
                summary
                Spacer(minLength: 0)
                shipButton
            }
            VStack(alignment: .leading, spacing: 8) {
                scopePicker
                HStack(spacing: 10) {
                    summary
                    Spacer(minLength: 0)
                    shipButton
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var scopePicker: some View {
        Picker("Show", selection: Binding(get: { model.scope }, set: { model.changeScope(to: $0) })) {
            Text("Branch").tag(Changes.Scope.branch)
            Text("Uncommitted").tag(Changes.Scope.uncommitted)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help(model.scope == .branch ? "Everything since \(model.base.isEmpty ? "the branch began" : model.base)" : "Not committed yet")
    }

    @ViewBuilder private var summary: some View {
        if let files = model.files, !files.isEmpty {
            let count = files.count == 1 ? "1 file" : "\(files.count) files"
            if isWide {
                Text(count).foregroundStyle(.secondary)
                ChangeCounts(added: files.reduce(0) { $0 + $1.file.added }, removed: files.reduce(0) { $0 + $1.file.removed })
            } else {
                Menu {
                    ForEach(files) { file in Button(file.name) { jump(to: file.id) } }
                } label: {
                    MenuLabel(title: count)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
        }
        if model.isLoading, model.files != nil { ProgressView().controlSize(.small) }
    }

    private var shipButton: some View {
        Button(action: ship) { Text(isWide ? "Commit and Push…" : "Commit…").fingerSized() }.fixedSize()
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let files = model.files {
            if files.isEmpty {
                ContentUnavailableView(
                    model.note ?? (model.scope == .branch ? "No changes" : "Nothing uncommitted"),
                    systemImage: "doc.on.doc",
                    description: Text(model.note == nil ? "Files this agent changes show up here." : "Changes need a git repository.")
                )
            } else if isWide {
                HStack(spacing: 0) {
                    fileList(files).frame(width: 240)
                    Divider()
                    diffs(files)
                }
            } else {
                diffs(files)
            }
        } else if let problem = model.problem {
            ContentUnavailableView {
                Label("Couldn’t load the changes", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await model.load(agent.id, from: host) } }
            }
        } else {
            ProgressView("Reading the changes…")
        }
    }

    private func fileList(_ files: [FileDiff]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(files) { file in
                    Button { jump(to: file.id) } label: {
                        HStack(spacing: 6) {
                            StatusMark(status: file.file.status)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.name).lineLimit(1).truncationMode(.middle)
                                if !file.folder.isEmpty {
                                    Text(file.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                            Spacer(minLength: 4)
                            if comments(in: file.id) > 0 {
                                Label("\(comments(in: file.id))", systemImage: "text.bubble")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("\(comments(in: file.id)) comments")
                            }
                            ChangeCounts(added: file.file.added, removed: file.file.removed).font(.caption)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(selected == file.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(file.id)
                }
            }
            .font(.callout)
            .padding(8)
        }
    }

    private func diffs(_ files: [FileDiff]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(files) { file in
                        Section {
                            if !model.isFolded(file) { lines(of: file) }
                        } header: {
                            header(file)
                        }
                        .id(file.id)
                    }
                }
            }
            .scrollPosition($position)
            // The keyboard comes and goes, and the comment grows.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.bottom } action: { _, _ in
                if isCommenting { proxy.scrollTo(CommentEditor.id) }
            }
            .onChange(of: editorHeight) { if isCommenting { proxy.scrollTo(CommentEditor.id) } }
            .onPreferenceChange(IsWriting.self) { [$isCommenting] in $isCommenting.wrappedValue = $0 }
        }
    }

    private func header(_ file: FileDiff) -> some View {
        Button { model.toggle(file) } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(model.isFolded(file) ? 0 : 90))
                StatusMark(status: file.file.status)
                Text("\(Text(file.folder.isEmpty ? "" : file.folder + "/").foregroundStyle(.secondary))\(Text(file.name).fontWeight(.medium))")
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                ChangeCounts(added: file.file.added, removed: file.file.removed)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .contextMenu { Button("Copy Path", systemImage: "square.on.square") { Clipboard.copy(file.id) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityValue(model.isFolded(file) ? "Collapsed" : "Expanded")
    }

    @ViewBuilder private func lines(of file: FileDiff) -> some View {
        if let lines = file.lines, !lines.isEmpty {
            let placed = place(draft.comments.filter { $0.path == file.id }, in: file)
            let unfinished = draft.unfinished.flatMap { $0.path == file.id ? $0 : nil }
            let unfinishedLine = unfinished.flatMap(file.line)?.id
            if unfinished != nil, unfinishedLine == nil { editor }
            ForEach(placed[nil] ?? []) { comment($0) }
            let digits = String(lines.reduce(0) { max($0, $1.newNumber ?? 0, $1.oldNumber ?? 0) }).count
            ForEach(lines) { line in
                // One view per line, so the lazy stack can count them without building them.
                VStack(alignment: .leading, spacing: 0) {
                    DiffLineView(line: line, digits: digits, showsBothNumbers: isWide) { startComment(on: line, in: file) }
                        .equatable()
                    ForEach(placed[line.id] ?? []) { comment($0) }
                    if line.id == unfinishedLine { editor }
                }
            }
        } else {
            Text(file.lines == nil ? "This file is binary or too large to show." : "No text changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(16)
        }
    }

    /// Comments by the line they are about. Those whose line is gone come under nil.
    private func place(_ comments: [AgentDraft.Comment], in file: FileDiff) -> [DiffLine.ID?: [AgentDraft.Comment]] {
        Dictionary(grouping: comments) { file.line(of: $0)?.id }
    }

    private func comment(_ comment: AgentDraft.Comment) -> some View {
        CommentView(comment: comment) { draft.comments.removeAll { $0.id == comment.id } }
    }

    private var editor: some View {
        CommentEditor(text: Binding { draft.unfinished?.text ?? "" } set: { draft.unfinished?.text = $0 }, isContinued: isCommenting) {
            draft.finishComment()
        } cancel: {
            draft.unfinished = nil
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { editorHeight = $0 }
        .id(CommentEditor.id)
    }

    /// A comment being written on another line is kept.
    private func startComment(on line: DiffLine, in file: FileDiff) {
        guard let number = line.number else { return }
        if let unfinished = draft.unfinished, unfinished.path == file.id, file.line(of: unfinished)?.id == line.id { return }
        draft.finishComment()
        draft.unfinished = .init(path: file.id, line: number, isRemoved: line.kind == .removed, code: line.text, text: "")
    }

    private func jump(to file: String) {
        selected = file
        if model.folded.contains(file) { model.folded.remove(file) }
        position.scrollTo(id: file, anchor: .top)
    }

    private func comments(in path: String) -> Int { draft.comments.count { $0.path == path } }
}

private struct StatusMark: View {
    let status: Changes.File.Status

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(.secondary)
            .accessibilityLabel(title)
            .help(title)
    }

    private var symbol: String {
        switch status {
        case .added: "plus.square"
        case .modified: "square.and.pencil"
        case .deleted: "minus.square"
        case .renamed: "arrow.right.square"
        }
    }

    private var title: String {
        switch status {
        case .added: "Added"
        case .modified: "Changed"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        }
    }
}

extension Color {
    /// System green and red are too light for small text on white.
    static let addedLines = signalGreen
    static let removedLines = Color.red.mix(with: .primary, by: 0.3)
}

struct ChangeCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 5) {
            if added > 0 { Text("+\(added)").foregroundStyle(Color.addedLines) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(Color.removedLines) }
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) lines added, \(removed) removed")
    }
}

/// One line of code. Compared by value so scrolling a long diff only draws what is new.
private struct DiffLineView: View, @MainActor Equatable {
    let line: DiffLine
    let digits: Int
    let showsBothNumbers: Bool
    let comment: () -> Void
    @State private var isHovering = false

    static func == (a: Self, b: Self) -> Bool {
        a.line == b.line && a.digits == b.digits && a.showsBothNumbers == b.showsBothNumbers
    }

    var body: some View {
        switch line.kind {
        case .gap:
            HStack(spacing: 8) {
                Image(systemName: "ellipsis")
                Text(line.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.quietFill)
        case .note:
            Text(line.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
        case .context, .added, .removed:
            code
        }
    }

    private var code: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Button(action: comment) {
                HStack(spacing: 6) {
                    if showsBothNumbers {
                        number(line.oldNumber)
                        number(line.newNumber)
                    } else {
                        number(line.number)
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 6)
                .overlay(alignment: .trailing) {
                    if isHovering {
                        Image(systemName: "plus.bubble.fill")
                            .font(.callout)
                            .foregroundStyle(.tint)
                            .background(.background, in: .rect(cornerRadius: 3))
                            .padding(.trailing, 4)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Comment on this line")
            Text(mark)
                .foregroundStyle(color ?? .secondary)
                .fontWeight(.bold)
                .frame(width: 14)
            Text(line.text.isEmpty ? " " : line.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                #if os(macOS)
                .textSelection(.enabled)
                #endif
        }
        .font(.callout.monospaced())
        .padding(.vertical, 1)
        .padding(.trailing, 10)
        .background(color?.opacity(0.13) ?? .clear)
        .contentShape(.rect)
        #if os(macOS)
        .onHover { isHovering = $0 }
        #else
        .onTapGesture(perform: comment)
        #endif
        .contextMenu {
            Button("Comment on This Line", systemImage: "text.bubble", action: comment)
            Button("Copy Line", systemImage: "square.on.square") { Clipboard.copy(line.text) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spokenKind) \(line.number ?? 0): \(line.text)")
        .accessibilityAction(named: "Comment on This Line", comment)
    }

    private func number(_ value: Int?) -> some View {
        // Hidden zeros hold the column's width without measuring every line.
        Text(String(repeating: "0", count: max(digits, 2)))
            .hidden()
            .overlay(alignment: .trailing) { Text(value.map(String.init) ?? "") }
            .font(.caption.monospaced())
            .foregroundStyle(.tertiary)
    }

    private var mark: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        default: " "
        }
    }

    private var color: Color? {
        switch line.kind {
        case .added: .addedLines
        case .removed: .removedLines
        default: nil
        }
    }

    private var spokenKind: String {
        switch line.kind {
        case .added: "Added line"
        case .removed: "Removed line"
        default: "Line"
        }
    }
}

private struct CommentView: View {
    let comment: AgentDraft.Comment
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "text.bubble").foregroundStyle(.secondary)
            Text(comment.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Remove Comment", systemImage: "xmark", action: remove)
                .labelStyle(.iconOnly)
                .quietButton()
                .foregroundStyle(.secondary)
                #if os(iOS)
                .padding(-12)
                #endif
        }
        .font(.callout)
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct CommentEditor: View {
    static let id = "comment being written"
    @Binding var text: String
    let add: () -> Void
    let cancel: () -> Void
    @State private var cursor = 0
    @State private var isFocused: Bool

    /// Someone who starts a comment wants to write, and goes on writing when the agent's work moves it to another line.
    /// Scrolling back to one from earlier shouldn't bring up a keyboard.
    init(text: Binding<String>, isContinued: Bool, add: @escaping () -> Void, cancel: @escaping () -> Void) {
        _text = text
        self.add = add
        self.cancel = cancel
        _isFocused = State(initialValue: isContinued || text.wrappedValue.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A text field would select everything each time the agent's work moves this to another line.
            ComposerTextView(text: $text, cursor: $cursor, isFocused: $isFocused, label: "Comment on this line") { key in
                switch key {
                case .send: if canAdd { add() }
                case .escape: cancel()
                case .complete, .up, .down: return false
                }
                return true
            }
            .labelled()
            .padding(6)
            .background(.background, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            HStack {
                Button("Add Comment", action: add)
                    .primaryButton()
                    .disabled(!canAdd)
                Button("Cancel", action: cancel)
                Spacer(minLength: 0)
            }
            #if os(macOS)
            .controlSize(.small)
            #endif
        }
        .padding(12)
        .preference(key: IsWriting.self, value: isFocused)
    }

    private var canAdd: Bool { !text.allSatisfy(\.isWhitespace) }
}
