import SwiftUI

/// Draws Markdown with system text styles.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    var spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block, isFirst: index == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    /// Nothing above it to keep a heading away from.
    let isFirst: Bool
    /// The block above or below is another piece of the same one.
    var joinsAbove = false
    var joinsBelow = false

    var body: some View {
        switch block {
        case .paragraph(let text):
            MarkdownText(text)
        case .heading(let level, let text):
            MarkdownText(text)
                .font(level == 1 ? .title2 : level == 2 ? .title3 : .headline)
                .fontWeight(.semibold)
                .padding(.top, isFirst ? 0 : 8)
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let code):
            CodeBlock(language: language, code: code, joinsAbove: joinsAbove, joinsBelow: joinsBelow)
        case .codeTitle(let language, let code):
            CodeTitle(language: language, code: code)
                .background(.quietFill, in: .rect(topLeadingRadius: 8, topTrailingRadius: 8))
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    ListItemView(item: item)
                }
            }
        case .quote(let blocks):
            MarkdownView(blocks: blocks)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(width: 3)
                }
        case .table(let table):
            MarkdownTable(table: table)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }
}

private struct ListItemView: View {
    let item: MarkdownBlock.ListItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                switch item.marker {
                case .bullet: Text("•").accessibilityHidden(true)
                case .number(let number): Text("\(number).").monospacedDigit()
                case .task(let isDone):
                    Image(systemName: isDone ? "checkmark.square" : "square")
                        .accessibilityLabel(isDone ? "Done" : "Not done")
                }
            }
            .foregroundStyle(.secondary)
            .frame(minWidth: 16, alignment: .trailing)
            MarkdownView(blocks: item.blocks, spacing: 5)
        }
    }
}

/// Text that marks what is being searched for.
struct MarkdownText: View {
    @Environment(\.highlightedText) private var highlighted
    let text: AttributedString

    init(_ text: AttributedString) { self.text = text }
    init(verbatim text: String) { self.text = AttributedString(text) }

    var body: some View {
        Text(marked)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(SafeLinks())
    }

    private var marked: AttributedString {
        guard !highlighted.isEmpty else { return text }
        var result = text
        var start = result.startIndex
        while start < result.endIndex,
              let range = result[start...].range(of: highlighted, options: [.caseInsensitive, .diacriticInsensitive]) {
            result[range].backgroundColor = .yellow.opacity(0.45)
            start = range.upperBound
        }
        return result
    }
}

extension EnvironmentValues {
    /// What Find is looking for. Empty when it isn't open.
    @Entry var highlightedText = ""
}

private struct CodeTitle: View {
    let language: String?
    let code: String

    var body: some View {
        HStack {
            Text(language ?? "Code")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            CopyButton(text: code)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.top, 5)
    }
}

private struct CodeBlock: View {
    let language: String?
    let code: String
    let joinsAbove: Bool
    let joinsBelow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !joinsAbove { CodeTitle(language: language, code: code) }
            ScrollView(.horizontal) {
                MarkdownText(verbatim: code)
                    .font(.callout.monospaced())
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.bottom, joinsBelow ? 0 : 10)
                    .padding(.top, joinsAbove ? 0 : 2)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .background(.quietFill, in: .rect(cornerRadii: corners))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Code block")
    }

    private var corners: RectangleCornerRadii {
        let top: CGFloat = joinsAbove ? 0 : 8, bottom: CGFloat = joinsBelow ? 0 : 8
        return .init(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top)
    }
}

/// Copies text and says so for a moment.
struct CopyButton: View {
    let text: String
    @State private var hasCopied = false

    var body: some View {
        Button {
            Clipboard.copy(text)
            hasCopied = true
        } label: {
            Label(hasCopied ? "Copied" : "Copy", systemImage: hasCopied ? "checkmark" : "square.on.square")
                .labelStyle(.iconOnly)
                .font(.caption)
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Copy")
        .task(id: hasCopied) {
            guard hasCopied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            hasCopied = false
        }
    }
}

enum Clipboard {
    @MainActor static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// Columns share the width that is there; a table that still can't fit scrolls sideways.
private struct MarkdownTable: View {
    let table: MarkdownBlock.Table
    @State private var available: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal) {
            TableLayout(columns: table.header.count, available: available) {
                ForEach(Array(([table.header] + table.rows).enumerated()), id: \.offset) { row, cells in
                    ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                        MarkdownText(cell)
                            .fontWeight(row == 0 ? .semibold : nil)
                            .multilineTextAlignment(textAlignment(column))
                            .frame(maxWidth: .infinity, alignment: alignment(column))
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                    }
                    // The outline already closes the last row.
                    Divider().opacity(row == table.rows.count ? 0 : 1)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .font(.callout)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .clipShape(.rect(cornerRadius: 8))
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { available = $0 }
    }

    private func alignment(_ column: Int) -> SwiftUI.Alignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Lays out rows of `columns` cells, each followed by a divider.
private struct TableLayout: Layout {
    let columns: Int
    let available: CGFloat
    private let narrowest: CGFloat = 96

    struct Sizes {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Sizes { Sizes() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes) -> CGSize {
        cache = sizes(subviews)
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes) {
        var y = bounds.minY
        for (row, height) in cache.heights.enumerated() {
            var x = bounds.minX
            for (column, width) in cache.widths.enumerated() {
                subviews[row * (columns + 1) + column].place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: nil))
                x += width
            }
            y += height
            subviews[row * (columns + 1) + columns]
                .place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: 1))
        }
    }

    private func sizes(_ subviews: Subviews) -> Sizes {
        let rows = subviews.count / (columns + 1)
        func cell(_ row: Int, _ column: Int) -> LayoutSubview { subviews[row * (columns + 1) + column] }
        var widths = (0..<columns).map { column in
            (0..<rows).map { ceil(cell($0, column).sizeThatFits(.unspecified).width) }.max() ?? 0
        }
        let total = widths.reduce(0, +)
        if available > 0, total > available {
            // Narrow columns keep their width; wide ones split the rest.
            var left = available, open = columns
            for column in widths.indices.sorted(by: { widths[$0] < widths[$1] }) {
                widths[column] = max(min(widths[column], narrowest), min(widths[column], left / CGFloat(open)))
                left -= widths[column]
                open -= 1
            }
        } else if available > 0, total > 0 {
            widths = widths.map { $0 * available / total }
        }
        let heights = (0..<rows).map { row in
            (0..<columns).map { ceil(cell(row, $0).sizeThatFits(.init(width: widths[$0], height: nil)).height) }.max() ?? 0
        }
        return Sizes(widths: widths, heights: heights)
    }
}
