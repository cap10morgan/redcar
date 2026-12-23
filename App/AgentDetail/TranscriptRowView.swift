import RedcarModel
import SwiftUI

struct TranscriptRowView: View {
    let row: TranscriptRow
    /// This message started the agent, so it wasn't an answer to anything.
    let startedAgent: Bool
    let model: TranscriptModel
    /// Called just before something opens in place.
    var willToggle: () -> Void
    @State private var selecting: SelectableText?

    var body: some View {
        // The stack makes every row exactly one view. Without it a lazy stack builds all rows just to count them.
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if model.currentMatch == row.item, isMarkedWhenFound {
                    RoundedRectangle(cornerRadius: 8).fill(.quietFill).padding(.horizontal, -8)
                }
            }
            .sheet(item: $selecting) { SelectableTextSheet(content: $0) }
    }

    @ViewBuilder private var content: some View {
        switch row.content {
        case .user(let text, let answeredBy, let imageCount):
            UserMessage(text: text, answeredBy: answeredBy, imageCount: imageCount, startedAgent: startedAgent, date: row.date, willToggle: willToggle)
                .contextMenu { copyButtons(text) }
        case .assistant(let block, let message, let place):
            MarkdownBlockView(block: block, isFirst: place.isFirst, joinsAbove: place.joinsAbove, joinsBelow: place.joinsBelow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, place.isFirst ? 8 : place.joinsAbove ? 0 : 5)
                // Items of one list keep the distance they have within a piece of it.
                .padding(.bottom, place.isLast ? 8 : place.joinsBelow && !block.isList ? 0 : 5)
                .contextMenu { copyButtons(message) }
        case .unread(let text):
            MarkdownText(verbatim: text).padding(.vertical, 8)
        case .toolGroup(let group):
            ToolGroupLine(group: group, isExpanded: row.isExpanded, toggle: toggle)
        case .tool(let tool, let isInGroup):
            ToolLine(tool: tool, isExpanded: row.isExpanded, toggle: toggle) { selecting = SelectableText(title: "Output", text: $0) }
                .padding(.leading, isInGroup ? 22 : 0)
        case .milestone(let text, let symbol):
            Label { MarkdownText(verbatim: text) } icon: { Image(systemName: symbol) }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        case .note(let text):
            MarkdownText(verbatim: text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        case .problem(let text):
            Label { MarkdownText(verbatim: text) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            .font(.callout)
            .padding(.vertical, 8)
            .accessibilityLabel("Problem: \(text)")
        }
    }

    /// A message marks the words themselves, and a group isn't what was found.
    private var isMarkedWhenFound: Bool {
        switch row.content {
        case .assistant, .toolGroup: false
        default: true
        }
    }

    private func toggle() {
        willToggle()
        model.toggle(row.id)
    }

    @ViewBuilder private func copyButtons(_ text: String) -> some View {
        Button("Copy Message", systemImage: "square.on.square") { Clipboard.copy(text) }
        Button("Select Text…", systemImage: "selection.pin.in.out") { selecting = SelectableText(title: "Message", text: text) }
    }
}

private struct UserMessage: View {
    let text: String
    let answeredBy: String?
    let imageCount: Int
    let startedAgent: Bool
    let date: Date
    let willToggle: () -> Void
    @Environment(AppModel.self) private var app
    @State private var isExpanded = false

    /// The conversation remembers the trigger by name, so one renamed since can't be pointed out.
    private func showTrigger(named name: String) {
        let host = app.openAgent?.host
        if let host, let trigger = host.state.triggers.first(where: { $0.trigger.name == name }) {
            app.open(trigger: trigger.id, on: host.id)
        } else {
            app.screen = .triggers
        }
    }

    /// Prompts from triggers can carry a whole ticket.
    private var isLong: Bool { text.count > 900 || text.count(where: \.isNewline) > 12 }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let answeredBy {
                Button { showTrigger(named: answeredBy) } label: {
                    Label(startedAgent ? "Started by \(answeredBy)" : "Answered by \(answeredBy)", systemImage: "bolt.fill")
                        .font(.caption)
                        .multilineTextAlignment(.trailing)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Sent automatically. Show triggers.")
                .accessibilityHint("Shows your triggers")
            }
            VStack(alignment: .leading, spacing: 6) {
                if !text.isEmpty {
                    MarkdownText(verbatim: text)
                        .lineLimit(isLong && !isExpanded ? 8 : nil)
                }
                if isLong {
                    Button(isExpanded ? "Show Less" : "Show More") {
                        willToggle()
                        isExpanded.toggle()
                    }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if imageCount > 0 {
                    Label(imageCount == 1 ? "1 image" : "\(imageCount) images", systemImage: "photo")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quietFill, in: .rect(cornerRadius: 14))
        }
        .help(date.formatted(date: .abbreviated, time: .shortened))
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(answeredBy == nil ? "You wrote" : "Sent automatically")
    }
}

private struct ToolGroupLine: View {
    let group: ToolGroup
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        DisclosureLine(isExpanded: isExpanded, toggle: toggle) {
            if let running = group.running {
                ProgressView().controlSize(.mini).frame(minWidth: 16)
                Text(running).lineLimit(1).truncationMode(.middle)
            } else {
                Image(systemName: "square.stack.3d.up").frame(minWidth: 16)
                Text(group.summary).lineLimit(2)
            }
            if group.failures > 0 {
                Label("\(group.failures) failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .labelStyle(.titleAndIcon)
            }
        }
    }
}

private struct ToolLine: View {
    let tool: TranscriptItem.ToolUse
    let isExpanded: Bool
    let toggle: () -> Void
    let showAll: (String) -> Void

    private static let linesShown = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DisclosureLine(isExpanded: isExpanded, toggle: toggle) {
                switch tool.status {
                case .running: ProgressView().controlSize(.mini).frame(minWidth: 16)
                case .done, .failed, .denied: Image(systemName: tool.verb.symbol).frame(minWidth: 16)
                }
                Text("\(tool.verbText) \(Text(firstLine).font(.callout.monospaced()))")
                    .lineLimit(1)
                    .truncationMode(.middle)
                switch tool.status {
                case .failed: Label("Failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                case .denied: Label("Not allowed", systemImage: "hand.raised.slash").foregroundStyle(.secondary)
                case .running, .done: EmptyView()
                }
            }
            if isExpanded { details }
        }
    }

    private var firstLine: String {
        String(tool.detail.prefix { !$0.isNewline }.prefix(300))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !tool.detail.isEmpty {
                HStack(alignment: .top) {
                    MarkdownText(verbatim: tool.detail)
                    Spacer(minLength: 8)
                    CopyButton(text: tool.detail)
                }
            }
            Divider()
            if let output = tool.output, !output.isEmpty {
                let shown = shortened(output)
                HStack(alignment: .top) {
                    MarkdownText(verbatim: shown.text)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    CopyButton(text: output)
                }
                if shown.isPartial {
                    Button("Show All Output…") { showAll(output) }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.medium))
                }
            } else {
                Text(tool.status == .running ? "No output yet" : "No output")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout.monospaced())
        .padding(10)
        .background(.quietFill, in: .rect(cornerRadius: 8))
        .padding(.leading, 24)
        .padding(.bottom, 6)
    }

    /// A build log can be a hundred thousand lines. Those open in a view made for it.
    private func shortened(_ output: String) -> (text: String, isPartial: Bool) {
        var end = output.startIndex, lines = 0, characters = 0
        while end < output.endIndex, lines < Self.linesShown, characters < 20_000 {
            if output[end].isNewline { lines += 1 }
            characters += 1
            end = output.index(after: end)
        }
        return end == output.endIndex ? (output, false) : (String(output[..<end]), true)
    }
}

/// A quiet one-line button with a chevron.
private struct DisclosureLine<Content: View>: View {
    let isExpanded: Bool
    let toggle: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                content
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

struct SelectableText: Identifiable {
    let id = UUID()
    var title: String
    var text: String
}

/// All of a long text, in a view that can select across lines.
struct SelectableTextSheet: View {
    let content: SelectableText
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TextEditor(text: .constant(content.text))
                .font(.callout.monospaced())
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 8)
                .navigationTitle(content.title)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.carRedFill) }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Copy All", systemImage: "square.on.square") { Clipboard.copy(content.text) }
                    }
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 460)
        #endif
    }
}
