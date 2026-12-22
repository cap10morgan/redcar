import Foundation
import SwiftUI

/// One block of a Markdown document, ready to draw.
enum MarkdownBlock: Hashable, Sendable {
    struct ListItem: Hashable, Sendable {
        enum Marker: Hashable, Sendable {
            case bullet
            case number(Int)
            case task(isDone: Bool)
        }

        var marker: Marker
        var blocks: [MarkdownBlock]
    }

    struct Table: Hashable, Sendable {
        enum Alignment: Hashable, Sendable { case leading, center, trailing }
        var alignments: [Alignment]
        var header: [AttributedString]
        /// Every row has as many cells as there are columns.
        var rows: [[AttributedString]]
    }

    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(language: String?, String)
    case list([ListItem])
    case quote([MarkdownBlock])
    case table(Table)
    case rule
}

extension MarkdownBlock {
    func contains(_ query: String) -> Bool {
        func has(_ text: AttributedString) -> Bool { String(text.characters).localizedStandardContains(query) }
        return switch self {
        case .paragraph(let text), .heading(_, let text): has(text)
        case .code(_, let code): code.localizedStandardContains(query)
        case .list(let items): items.contains { $0.blocks.contains { $0.contains(query) } }
        case .quote(let blocks): blocks.contains { $0.contains(query) }
        case .table(let table): (table.header + table.rows.joined()).contains(where: has)
        case .rule: false
        }
    }

    /// Deeper than anyone writes, shallow enough to draw.
    private static let deepestNesting = 24

    /// Never fails: text that isn't valid Markdown comes back as a paragraph.
    static func parse(_ source: String) -> [MarkdownBlock] {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let text = try? AttributedString(markdown: source, options: options) else {
            return source.isEmpty ? [] : [.paragraph(AttributedString(source))]
        }
        let root = Node(kind: nil, id: 0)
        for run in text.runs {
            var piece = AttributedString(text[run.range])
            piece.presentationIntent = nil
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                // Claude writes for a terminal, where a new line is a new line.
                piece = AttributedString("\n")
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                piece.backgroundColor = Color.primary.opacity(0.07)
            }
            // HTML has no intent. Show it as written, where it was written.
            let intent = run.presentationIntent ?? PresentationIntent(.paragraph, identity: -1)
            root.insert(piece, at: intent.components.reversed().prefix(deepestNesting))
        }
        return root.blocks
    }

    /// Foundation describes blocks as a path of nested intents on each run. This is that tree again.
    private final class Node {
        let kind: PresentationIntent.Kind?
        let id: Int
        var children: [Node] = []
        var text = AttributedString()

        init(kind: PresentationIntent.Kind?, id: Int) {
            self.kind = kind
            self.id = id
        }

        func insert(_ piece: AttributedString, at path: some Collection<PresentationIntent.IntentType>) {
            guard let next = path.first else {
                text += piece
                return
            }
            if children.last?.id != next.identity || children.last?.kind != next.kind {
                children.append(Node(kind: next.kind, id: next.identity))
            }
            children.last?.insert(piece, at: path.dropFirst())
        }

        /// This node's own text and children as blocks.
        var blocks: [MarkdownBlock] {
            var result: [MarkdownBlock] = text.characters.isEmpty ? [] : [.paragraph(text)]
            result += children.compactMap(\.block)
            return result
        }

        private var block: MarkdownBlock? {
            switch kind {
            case .header(let level): return .heading(level: level, text)
            case .codeBlock(let language):
                var code = String(text.characters)
                if code.hasSuffix("\n") { code.removeLast() }
                return .code(language: language.flatMap { $0.isEmpty ? nil : $0 }, code)
            case .orderedList: return .list(children.map { $0.item(isOrdered: true) })
            case .unorderedList: return .list(children.map { $0.item(isOrdered: false) })
            case .blockQuote: return .quote(blocks)
            case .thematicBreak: return .rule
            case .table(let columns): return .table(table(columns))
            default:
                let blocks = blocks
                return blocks.count > 1 ? .quote(blocks) : blocks.first
            }
        }

        private func item(isOrdered: Bool) -> ListItem {
            var blocks = blocks
            if isOrdered, case .listItem(let ordinal) = kind { return ListItem(marker: .number(ordinal), blocks: blocks) }
            for (mark, isDone) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] {
                if case .paragraph(var text)? = blocks.first, String(text.characters.prefix(4)) == mark {
                    text.characters.removeFirst(4)
                    blocks[0] = .paragraph(text)
                    return ListItem(marker: .task(isDone: isDone), blocks: blocks)
                }
            }
            return ListItem(marker: .bullet, blocks: blocks)
        }

        private func table(_ columns: [PresentationIntent.TableColumn]) -> Table {
            // Empty cells have no text, so no node. Put the others where they say they belong.
            func cells(_ row: Node) -> [AttributedString] {
                var cells = Array(repeating: AttributedString(), count: columns.count)
                for cell in row.children {
                    if case .tableCell(let column) = cell.kind, cells.indices.contains(column) { cells[column] = cell.text }
                }
                return cells
            }
            let header = children.first { $0.kind == .tableHeaderRow }
            return Table(
                alignments: columns.map {
                    switch $0.alignment {
                    case .center: .center
                    case .right: .trailing
                    default: .leading
                    }
                },
                header: header.map(cells) ?? Array(repeating: AttributedString(), count: columns.count),
                rows: children.filter { $0.kind != .tableHeaderRow }.map(cells)
            )
        }
    }
}
