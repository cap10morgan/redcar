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
    @State private var editing: CommentTarget?
    /// The file last chosen in the list.
    @State private var selected: String?

    struct CommentTarget: Equatable {
        var path: String
        var line: DiffLine
    }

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
        Button(isWide ? "Commit and Push…" : "Commit…", action: ship).fixedSize()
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
        .accessibilityLabel("Changes")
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
            let digits = String(lines.reduce(0) { max($0, $1.newNumber ?? 0, $1.oldNumber ?? 0) }).count
            ForEach(lines) { line in
                // One view per line, so the lazy stack can count them without building them.
                VStack(alignment: .leading, spacing: 0) {
                    DiffLineView(line: line, digits: digits, showsBothNumbers: isWide) { editing = CommentTarget(path: file.id, line: line) }
                        .equatable()
                    ForEach(comments(on: line, in: file.id)) { comment in
                        CommentView(comment: comment) { draft.comments.removeAll { $0.id == comment.id } }
                    }
                    if editing == CommentTarget(path: file.id, line: line) {
                        CommentEditor { finishComment($0, on: line, in: file.id) }
                    }
                }
            }
        } else {
            Text(file.lines == nil ? "This file is binary or too large to show." : "No text changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(16)
        }
    }

    private func comments(on line: DiffLine, in path: String) -> [AgentDraft.Comment] {
        guard !draft.comments.isEmpty, let number = line.number else { return [] }
        return draft.comments.filter { $0.path == path && $0.line == number && $0.isRemoved == (line.kind == .removed) }
    }

    private func finishComment(_ text: String?, on line: DiffLine, in path: String) {
        if let text, let number = line.number {
            draft.comments.append(.init(path: path, line: number, isRemoved: line.kind == .removed, code: line.text, text: text))
        }
        editing = nil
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

struct ChangeCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 5) {
            if added > 0 { Text("+\(added)").foregroundStyle(.green) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(.red) }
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
        case .added: .green
        case .removed: .red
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
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct CommentEditor: View {
    /// Nil when cancelled.
    let finish: (String?) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Comment on this line", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .focused($isFocused)
                .onSubmit(add)
            HStack {
                Button("Add Comment", action: add)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty)
                Button("Cancel") { finish(nil) }
                Spacer(minLength: 0)
            }
            .controlSize(.small)
        }
        .padding(12)
        .onAppear { isFocused = true }
        #if os(macOS)
        .onExitCommand { finish(nil) }
        #endif
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func add() { if !trimmed.isEmpty { finish(trimmed) } }
}
