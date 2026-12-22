import PhotosUI
import RedcarModel
import SwiftUI

/// Where people write to an agent.
struct Composer: View {
    let host: HostModel
    let agent: Agent
    @Binding var draft: AgentDraft
    @Binding var isFocused: Bool
    /// Escape, when the composer has no use for it.
    var onEscape: () -> Void

    @State private var cursor = 0
    @State private var suggestions: [Suggestion] = []
    @State private var chosen = 0
    @State private var completion: Completion?
    @State private var commands: [SlashCommand]?
    @State private var photos: [PhotosPickerItem] = []
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var isTargeted = false
    @State private var isSending = false
    @State private var problem: String?
    @State private var standingAnswer: String?

    struct Suggestion: Identifiable, Equatable {
        /// What goes in the text.
        var id: String
        var title: String
        var detail: String
        var symbol: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !suggestions.isEmpty { suggestionList }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !draft.images.isEmpty { imageStrip }
                if !draft.comments.isEmpty { commentsMenu }
                field
                controls
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.background, in: .rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isTargeted ? 2 : 1)
            }
        }
        .dropDestination(for: DroppedImage.self) { images, _ in
            attach(images.map(\.data))
            return !images.isEmpty
        } isTargeted: { isTargeted = $0 }
        .photosPicker(isPresented: $isPickingPhotos, selection: $photos, maxSelectionCount: 10, matching: .images)
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.image], allowsMultipleSelection: true, onCompletion: importFiles)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var data: [Data] = []
                for item in items { if let image = try? await item.loadTransferable(type: Data.self) { data.append(image) } }
                attach(data)
            }
        }
        .task(id: CompletionRequest(text: draft.text, cursor: cursor)) { await complete() }
        .sheet(item: Binding(get: { standingAnswer.map(StandingAnswer.init) }, set: { standingAnswer = $0?.text })) {
            StandingAnswerSheet(host: host, agent: agent, answer: $0.text) { draft = AgentDraft() }
        }
    }

    private struct StandingAnswer: Identifiable {
        var text: String
        var id: String { text }
    }

    // MARK: Text

    private var field: some View {
        ComposerTextView(
            text: $draft.text,
            cursor: $cursor,
            isFocused: $isFocused,
            label: placeholder,
            isCompleting: !suggestions.isEmpty,
            onKey: handle,
            onPasteImages: attach
        )
        .overlay(alignment: .topLeading) {
            if draft.text.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect)
    }

    private var placeholder: String {
        switch agent.state {
        case .waiting:
            if case .message = agent.request?.kind { "Answer" } else { "Message" }
        case .working: "Add something while it works"
        case .queued: "Add something before it starts"
        case .finished: "Ask for something else"
        case .failed, .stopped: "Reply to carry on"
        }
    }

    private func handle(_ key: ComposerKey) -> Bool {
        switch key {
        case .send:
            // Return with nothing to say does nothing, rather than adding a blank line.
            if canSend { send() }
            return true
        case .complete:
            guard suggestions.indices.contains(chosen) else { return false }
            accept(suggestions[chosen])
            return true
        case .up, .down:
            guard !suggestions.isEmpty else { return false }
            chosen = (chosen + (key == .down ? 1 : -1) + suggestions.count) % suggestions.count
            return true
        case .escape:
            if suggestions.isEmpty { onEscape() } else { suggestions = [] }
            return true
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 12) {
            Menu {
                Button("Photos…", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
                Button("Image Files…", systemImage: "folder") { isPickingFiles = true }
            } label: {
                Label("Add Images", systemImage: "plus").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add images")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { AgentSettingMenus(host: host, agent: agent) }
                AgentSettingsMenu(host: host, agent: agent)
            }
            Spacer(minLength: 0)
            if canAnswerAlways {
                Button("Always Answer Like This…") { standingAnswer = draft.message }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tint)
                    .lineLimit(1)
            }
            if agent.state == .working, draft.isEmpty {
                Button("Stop", systemImage: "stop.circle.fill") { host.run(.interrupt(agent.id)) }
                    .foregroundStyle(.primary)
                    .symbolRenderingMode(.hierarchical)
                    .modifier(RoundButton())
                    .help("Stop (Esc)")
            } else {
                Button(agent.state == .working ? "Send While Working" : "Send", systemImage: "arrow.up.circle.fill", action: send)
                    .foregroundStyle(canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .modifier(RoundButton())
                    .disabled(!canSend)
                    .help(agent.state == .working ? "Send. The agent reads it at its next step." : "Send")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .menuStyle(.button)
        .buttonStyle(.plain)
    }

    private struct RoundButton: ViewModifier {
        func body(content: Content) -> some View {
            content
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.title)
                .contentShape(.circle)
        }
    }

    private var canSend: Bool { !draft.isEmpty && !isSending }

    private var canAnswerAlways: Bool {
        guard case .message = agent.request?.kind else { return false }
        return draft.images.isEmpty && draft.comments.isEmpty && canSend
    }

    private func send() {
        guard canSend else { return }
        let sent = draft
        // Only a question can be answered in words. Anything else is a message for later.
        let requestID: String? = switch agent.request?.kind {
        case .message, .questions: agent.request?.id
        default: nil
        }
        draft = AgentDraft()
        cursor = 0
        suggestions = []
        problem = nil
        isSending = true
        Task {
            defer { isSending = false }
            do {
                _ = try await host.perform(.reply(agent.id, .text(sent.message, images: sent.images.map(\.data)), requestID: requestID))
            } catch {
                problem = error.localizedDescription
                // Give the words back unless new ones have been started.
                if draft.isEmpty { draft = sent }
            }
        }
    }

    // MARK: Images and comments

    private var imageStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(draft.images) { image in
                    if let picture = Image(data: image.data) {
                        picture
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(alignment: .topTrailing) {
                                Button("Remove Image", systemImage: "xmark.circle.fill") { draft.images.removeAll { $0.id == image.id } }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.plain)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .padding(3)
                            }
                            .accessibilityLabel("Attached image")
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private var commentsMenu: some View {
        Menu {
            ForEach(draft.comments) { comment in
                Menu("\((comment.path as NSString).lastPathComponent), line \(comment.line): \(comment.text)") {
                    Button("Remove Comment", role: .destructive) { draft.comments.removeAll { $0.id == comment.id } }
                }
            }
            Divider()
            Button("Remove All Comments", role: .destructive) { draft.comments = [] }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.bubble")
                MenuLabel(title: draft.comments.count == 1 ? "1 comment on changes" : "\(draft.comments.count) comments on changes")
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .font(.callout)
        .foregroundStyle(.secondary)
        .help("These go with your next message")
    }

    private func attach(_ data: [Data]) {
        Task {
            for item in data {
                if let image = await ComposerImage.prepare(item) {
                    draft.images.append(.init(data: image))
                } else {
                    problem = "That image couldn’t be read."
                }
            }
        }
    }

    private func importFiles(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            attach(urls.compactMap { url in
                let isScoped = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            })
        case .failure(let error): problem = error.localizedDescription
        }
    }

    // MARK: Completion

    private struct CompletionRequest: Equatable {
        var text: String
        var cursor: Int
    }

    private func complete() async {
        guard let wanted = Completion(text: draft.text, cursor: cursor) else {
            completion = nil
            if !suggestions.isEmpty { suggestions = [] }
            return
        }
        let found: [Suggestion]
        switch wanted.kind {
        case .file:
            // Let a few letters arrive before asking a Mac that may be across the network.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, case .files(let paths)? = try? await host.perform(.searchFiles(folder: agent.workingPath, query: wanted.query)) else { return }
            found = paths.map { Suggestion(id: $0, title: ($0 as NSString).lastPathComponent, detail: ($0 as NSString).deletingLastPathComponent, symbol: "doc") }
        case .command:
            if commands == nil, case .slashCommands(let all)? = try? await host.perform(.listSlashCommands(folder: agent.workingPath)) { commands = all }
            let query = wanted.query
            let matching = (commands ?? []).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            found = matching.filter { $0.name.lowercased().hasPrefix(query.lowercased()) }.map(Suggestion.init)
                + matching.filter { !$0.name.lowercased().hasPrefix(query.lowercased()) }.map(Suggestion.init)
        }
        guard !Task.isCancelled else { return }
        completion = wanted
        chosen = 0
        suggestions = Array(found.prefix(30))
    }

    private func accept(_ suggestion: Suggestion) {
        guard let completion else { return }
        let result = completion.accept(suggestion.id, in: draft.text)
        cursor = result.cursor
        draft.text = result.text
        suggestions = []
        isFocused = true
    }

    private var suggestionList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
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
                            .background(index == chosen ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == chosen ? .isSelected : [])
                    }
                }
                .padding(5)
            }
            .frame(maxHeight: 210)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: chosen) { _, index in
                if suggestions.indices.contains(index) { proxy.scrollTo(suggestions[index].id) }
            }
        }
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .accessibilityLabel("Suggestions")
    }
}

private extension Composer.Suggestion {
    init(_ command: SlashCommand) {
        self.init(id: command.name, title: "/" + command.name, detail: command.detail, symbol: "command")
    }
}
