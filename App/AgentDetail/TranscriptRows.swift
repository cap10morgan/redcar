import Foundation
import RedcarModel

/// What the conversation draws. Built off the main actor from the transcript.
struct TranscriptRow: Hashable, Identifiable, Sendable {
    enum Content: Hashable, Sendable {
        case user(text: String, answeredBy: String?, imageCount: Int)
        /// One block of a message, so long messages are drawn a piece at a time. `message` is all of it.
        case assistant(MarkdownBlock, message: String, Place)
        /// A message whose Markdown hasn't been read yet.
        case unread(String)
        /// Several tool uses in a row, folded into one line.
        case toolGroup(ToolGroup)
        case tool(TranscriptItem.ToolUse, isInGroup: Bool)
        /// A question or a plan, which are tools only to Claude Code.
        case milestone(String, symbol: String)
        case note(String)
        case problem(String)
    }

    /// Where a block is in its message.
    struct Place: Hashable, Sendable {
        var isFirst: Bool
        var isLast: Bool
        /// The row above or below is another piece of the same block.
        var joinsAbove: Bool
        var joinsBelow: Bool
    }

    var id: String
    /// The transcript entry this row is all or part of.
    var item: TranscriptItem.ID
    var date: Date
    var content: Content
    var isExpanded = false

    /// The message that started the agent. Notes about finding its project come before that.
    static func opening(of rows: [TranscriptRow]) -> String? {
        rows.first { if case .user = $0.content { true } else { false } }?.id
    }

    /// Shows a tool that is still going.
    var isRunning: Bool {
        switch content {
        case .tool(let tool, _): tool.status == .running
        case .toolGroup(let group): group.running != nil
        default: false
        }
    }
}

struct ToolGroup: Hashable, Sendable {
    /// "Read 3 files, ran 2 commands"
    var summary: String
    /// The one running now, if any.
    var running: String?
    var failures: Int
}

/// Turns a transcript into rows and remembers the Markdown it has read.
actor TranscriptRowBuilder {
    private var read: [TranscriptItem.ID: (text: String, pieces: [Piece])] = [:]

    /// A block, or part of a long one.
    private typealias Piece = (block: MarkdownBlock, place: TranscriptRow.Place)

    /// Reads the newest messages first and stops when `budget` is used up. `isComplete` is false if some are left.
    func rows(for items: [TranscriptItem], expanded: Set<String>, budget: Duration) -> (rows: [TranscriptRow], isComplete: Bool) {
        let isComplete = readMarkdown(in: items, budget: budget)
        var rows: [TranscriptRow] = []
        rows.reserveCapacity(items.count)
        var index = items.startIndex
        while index < items.endIndex {
            let item = items[index]
            guard let tool = item.tool else {
                appendRows(for: item, to: &rows)
                index += 1
                continue
            }
            var tools = [tool]
            while let next = items[safe: index + tools.count]?.tool { tools.append(next) }
            let run = items[index..<index + tools.count]
            index = run.endIndex
            if tools.count > 1 {
                let id = Self.groupID(startingWith: item.id)
                let isExpanded = expanded.contains(id)
                rows.append(TranscriptRow(id: id, item: item.id, date: item.date, content: .toolGroup(ToolGroup(tools)), isExpanded: isExpanded))
                guard isExpanded else { continue }
            }
            for (item, tool) in zip(run, tools) {
                rows.append(TranscriptRow(id: item.id, item: item.id, date: item.date, content: .tool(tool, isInGroup: tools.count > 1), isExpanded: expanded.contains(item.id)))
            }
        }
        return (rows, isComplete)
    }

    static func groupID(startingWith id: TranscriptItem.ID) -> String { "group-\(id)" }

    /// The group `id` is folded into, if it is in one.
    static func group(containing id: TranscriptItem.ID, in items: [TranscriptItem]) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].tool != nil else { return nil }
        var first = index
        while items[safe: first - 1]?.tool != nil { first -= 1 }
        guard first != index || items[safe: index + 1]?.tool != nil else { return nil }
        return groupID(startingWith: items[first].id)
    }

    private func readMarkdown(in items: [TranscriptItem], budget: Duration) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + budget
        for item in items.reversed() {
            guard case .assistant(let text) = item.kind, read[item.id]?.text != text else { continue }
            if clock.now > deadline { return false }
            read[item.id] = (text, Self.pieces(of: MarkdownBlock.parse(text)))
        }
        return true
    }

    private static func pieces(of blocks: [MarkdownBlock]) -> [Piece] {
        blocks.enumerated().flatMap { index, block in
            let pieces = block.pieces
            return pieces.enumerated().map { part, piece in
                Piece(block: piece, place: .init(
                    isFirst: index == 0 && part == 0, isLast: index == blocks.count - 1 && part == pieces.count - 1,
                    joinsAbove: part > 0, joinsBelow: part < pieces.count - 1
                ))
            }
        }
    }

    private func appendRows(for item: TranscriptItem, to rows: inout [TranscriptRow]) {
        let content: TranscriptRow.Content
        switch item.kind {
        case .user(let text, let answeredBy, let imageCount): content = .user(text: text, answeredBy: answeredBy, imageCount: imageCount)
        case .assistant(let text):
            guard let known = read[item.id], known.text == text else {
                content = .unread(text)
                break
            }
            for (index, piece) in known.pieces.enumerated() {
                rows.append(TranscriptRow(
                    id: index == 0 ? item.id : "\(item.id)-block-\(index)",
                    item: item.id,
                    date: item.date,
                    content: .assistant(piece.block, message: text, piece.place)
                ))
            }
            return
        case .tool(let tool):
            guard let milestone = tool.milestone, !item.isHidden else { return }
            content = .milestone(milestone.text, symbol: milestone.symbol)
        case .note(let text): content = .note(text)
        case .problem(let text): content = .problem(text)
        }
        rows.append(TranscriptRow(id: item.id, item: item.id, date: item.date, content: content))
    }
}

private extension TranscriptItem {
    /// Nil for a tool that is a milestone.
    var tool: ToolUse? { if case .tool(let tool) = kind, tool.milestone == nil { tool } else { nil } }

    /// A question or a plan that is still open is on the card below the conversation.
    var isHidden: Bool { if case .tool(let tool) = kind { tool.milestone != nil && tool.status == .running } else { false } }
}

private extension TranscriptItem.ToolUse {
    var milestone: (text: String, symbol: String)? {
        switch name {
        case "AskUserQuestion": ("Asked: \(detail)", "questionmark.bubble")
        case "EnterPlanMode": ("Started planning", "map")
        case "ExitPlanMode": (status == .done ? "Plan approved" : "Plan not approved", "map")
        default: nil
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The kinds of things Claude Code's tools do, for wording.
enum ToolVerb: Hashable, CaseIterable, Sendable {
    case read, edit, write, run, background, search, web, delegate, plan, skill, other

    init(tool name: String) {
        self = switch name {
        case "Read", "NotebookRead", "LS": .read
        case "Edit", "MultiEdit", "NotebookEdit": .edit
        case "Write": .write
        case "Bash", "PowerShell": .run
        case "BashOutput", "KillShell", "TaskOutput", "TaskStop", "Monitor": .background
        case "Grep", "Glob", "ToolSearch": .search
        case "WebFetch", "WebSearch": .web
        case "Task", "Agent": .delegate
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet": .plan
        case "Skill": .skill
        default: .other
        }
    }

    var symbol: String {
        switch self {
        case .read: "doc.text"
        case .edit: "pencil"
        case .write: "square.and.pencil"
        case .run, .background: "terminal"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .delegate: "person.2"
        case .plan: "checklist"
        case .skill: "book"
        case .other: "wrench.and.screwdriver"
        }
    }

    /// "read 3 files"
    func done(_ count: Int) -> String {
        switch self {
        case .read: count == 1 ? "read 1 file" : "read \(count) files"
        case .edit: count == 1 ? "made 1 edit" : "made \(count) edits"
        case .write: count == 1 ? "wrote 1 file" : "wrote \(count) files"
        case .run: count == 1 ? "ran 1 command" : "ran \(count) commands"
        case .background: "checked on background commands"
        case .search: count == 1 ? "searched once" : "searched \(count) times"
        case .web: count == 1 ? "looked something up online" : "looked \(count) things up online"
        case .delegate: count == 1 ? "asked a subagent" : "asked \(count) subagents"
        case .plan: "updated its list"
        case .skill: count == 1 ? "used 1 skill" : "used \(count) skills"
        case .other: count == 1 ? "used 1 other tool" : "used \(count) other tools"
        }
    }
}

extension TranscriptItem.ToolUse {
    var verb: ToolVerb { ToolVerb(tool: name) }

    /// "Ran", "Running": reads as a sentence with `detail` after it.
    var verbText: String {
        let isRunning = status == .running
        switch name {
        case "KillShell", "TaskStop": return isRunning ? "Stopping a background command" : "Stopped a background command"
        case "ToolSearch": return isRunning ? "Looking for a tool" : "Looked for a tool"
        default: break
        }
        return switch verb {
        case .read: isRunning ? "Reading" : "Read"
        case .edit: isRunning ? "Editing" : "Edited"
        case .write: isRunning ? "Writing" : "Wrote"
        case .run: isRunning ? "Running" : "Ran"
        case .background: isRunning ? "Checking on a background command" : "Checked on a background command"
        case .search: isRunning ? "Searching" : "Searched"
        case .web: isRunning ? "Looking up" : "Looked up"
        case .delegate: isRunning ? "Asking a subagent" : "Asked a subagent"
        case .plan: isRunning ? "Updating its list" : "Updated its list"
        case .skill: isRunning ? "Using the skill" : "Used the skill"
        case .other: isRunning ? "Using \(displayName)" : "Used \(displayName)"
        }
    }

    /// `mcp__jira__get_issue` reads better as "get issue (jira)".
    private var displayName: String {
        let parts = name.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return name }
        return "\(parts[2...].joined(separator: " ").replacing("_", with: " ")) (\(parts[1]))"
    }
}

extension ToolGroup {
    init(_ tools: [TranscriptItem.ToolUse]) {
        let counts = Dictionary(grouping: tools, by: \.verb).mapValues(\.count)
        let parts = ToolVerb.allCases.compactMap { verb in counts[verb].map(verb.done) }
        let sentence = parts.joined(separator: ", ")
        summary = sentence.prefix(1).uppercased() + sentence.dropFirst()
        running = tools.last { $0.status == .running }.map { "\($0.verbText) \($0.detail)" }
        failures = tools.count { $0.status == .failed || $0.status == .denied }
    }
}

/// Finds text in a conversation.
enum TranscriptSearch {
    /// The row that shows `query`, out of those that make up one entry.
    static func row(showing query: String, of item: TranscriptItem.ID, in rows: [TranscriptRow]) -> TranscriptRow.ID? {
        let candidates = rows.filter { $0.item == item }
        return candidates.first {
            if case .assistant(let block, _, _) = $0.content { block.contains(query) } else { false }
        }?.id ?? candidates.last?.id
    }

    /// The entries that contain `query`, oldest first. Ignores case and accents.
    static func matches(for query: String, in items: [TranscriptItem]) -> [TranscriptItem.ID] {
        guard !query.isEmpty else { return [] }
        return items.filter { item in
            guard !item.isHidden else { return false }
            let texts: [String] = switch item.kind {
            case .user(let text, _, _), .assistant(let text), .note(let text), .problem(let text): [text]
            case .tool(let tool): [tool.detail, tool.output ?? ""]
            }
            return texts.contains { $0.localizedStandardContains(query) }
        }.map(\.id)
    }
}
