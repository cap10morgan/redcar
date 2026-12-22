import Observation
import RedcarModel
import SwiftUI

/// Suggestions for the `@file` or `/command` being typed.
@MainActor
@Observable
final class CompletionModel {
    struct Suggestion: Identifiable, Equatable {
        /// What goes in the text.
        var id: String
        var title: String
        var detail: String
        var symbol: String
    }

    /// Everything the suggestions depend on.
    struct Question: Equatable {
        var text: String
        var cursor: Int
        var folder: String
        var host: UUID?
    }

    /// In UTF-16 units.
    var cursor = 0
    private(set) var suggestions: [Suggestion] = []
    private(set) var chosen = 0
    @ObservationIgnored private var commands: (folder: String, host: UUID, all: [SlashCommand])?

    func close() { suggestions = [] }

    func update(_ text: String, in folder: String, on host: HostModel) async {
        guard let wanted = Completion(text: text, cursor: cursor) else { return close() }
        let found: [Suggestion]
        switch wanted.kind {
        case .file:
            // Let a few letters arrive before asking a Mac that may be across the network.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let result = try? await host.perform(.searchFiles(folder: folder, query: wanted.query))
            found = if case .files(let paths)? = result { paths.map(Suggestion.init(path:)) } else { [] }
        case .command:
            if commands?.folder != folder || commands?.host != host.id {
                commands = nil
                if case .slashCommands(let all)? = try? await host.perform(.listSlashCommands(folder: folder)) { commands = (folder, host.id, all) }
            }
            let query = wanted.query.lowercased()
            let matching = (commands?.all ?? []).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            found = matching.filter { $0.name.lowercased().hasPrefix(query) }.map(Suggestion.init(command:))
                + matching.filter { !$0.name.lowercased().hasPrefix(query) }.map(Suggestion.init(command:))
        }
        guard !Task.isCancelled else { return }
        chosen = 0
        suggestions = Array(found.prefix(30))
    }

    /// Takes a key if there are suggestions for it to act on.
    func handle(_ key: ComposerKey, in text: inout String) -> Bool {
        guard suggestions.indices.contains(chosen) else { return false }
        switch key {
        case .send: return false
        case .complete: return accept(suggestions[chosen], in: &text)
        case .up, .down: chosen = (chosen + (key == .down ? 1 : -1) + suggestions.count) % suggestions.count
        case .escape: close()
        }
        return true
    }

    /// The suggestions may be older than the last letters typed, so it replaces what is there now.
    @discardableResult
    func accept(_ suggestion: Suggestion, in text: inout String) -> Bool {
        guard let completion = Completion(text: text, cursor: cursor) else { return false }
        let result = completion.accept(suggestion.id, in: text)
        cursor = result.cursor
        text = result.text
        close()
        return true
    }
}

private extension CompletionModel.Suggestion {
    init(command: SlashCommand) {
        self.init(id: command.name, title: "/" + command.name, detail: command.detail, symbol: "command")
    }

    init(path: String) {
        let path = path as NSString
        self.init(id: path as String, title: path.lastPathComponent, detail: path.deletingLastPathComponent, symbol: "doc")
    }
}

struct SuggestionList: View {
    let model: CompletionModel
    let accept: (CompletionModel.Suggestion) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        Button { accept(suggestion) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: suggestion.symbol).foregroundStyle(.secondary).frame(width: 16)
                                Text(suggestion.title).lineLimit(1).layoutPriority(1)
                                Text(suggestion.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .font(.callout)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(index == model.chosen ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == model.chosen ? .isSelected : [])
                    }
                }
                .padding(5)
            }
            .frame(maxHeight: 210)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.chosen) { _, index in
                if model.suggestions.indices.contains(index) { proxy.scrollTo(model.suggestions[index].id) }
            }
        }
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .accessibilityLabel("Suggestions")
    }
}
