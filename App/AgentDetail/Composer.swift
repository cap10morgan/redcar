import PhotosUI
import RedcarModel
import SwiftUI

/// Where people write to an agent.
struct Composer: View {
    let host: HostModel
    let agent: Agent
    @Bindable var message: MessageModel
    @Binding var isFocused: Bool
    /// Escape, when the composer has no use for it.
    var onEscape: () -> Void

    @State private var completion = CompletionModel()
    @State private var photos: [PhotosPickerItem] = []
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var isTargeted = false
    @State private var standingAnswer: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !completion.suggestions.isEmpty { SuggestionList(model: completion, accept: accept) }
            if let problem = message.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !message.draft.images.isEmpty { imageStrip }
                if !message.draft.comments.isEmpty { commentsMenu }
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
        .task(id: CompletionModel.Question(text: message.draft.text, cursor: completion.cursor, folder: agent.workingPath)) {
            await completion.update(message.draft.text, in: agent.workingPath, on: host)
        }
        .onAppear { message.isOnScreen = true }
        .onDisappear { message.isOnScreen = false }
        .sheet(item: Binding(get: { standingAnswer.map(StandingAnswer.init) }, set: { standingAnswer = $0?.text })) {
            StandingAnswerSheet(host: host, agent: agent, answer: $0.text)
        }
    }

    private struct StandingAnswer: Identifiable {
        var text: String
        var id: String { text }
    }

    // MARK: Text

    private var field: some View {
        ComposerTextView(
            text: $message.draft.text,
            cursor: $completion.cursor,
            isFocused: $isFocused,
            label: placeholder,
            isCompleting: !completion.suggestions.isEmpty,
            onKey: handle,
            onPasteImages: attach
        )
        .labelled()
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
        if completion.handle(key, in: &message.draft.text) { return true }
        switch key {
        case .send:
            // Return with nothing to say does nothing, rather than adding a blank line.
            send()
            return true
        case .escape:
            onEscape()
            return true
        case .complete, .up, .down: return false
        }
    }

    private func accept(_ suggestion: CompletionModel.Suggestion) {
        completion.accept(suggestion, in: &message.draft.text)
        isFocused = true
    }

    // MARK: Controls

    #if os(iOS)
    private static let controlSpacing: CGFloat = 2
    #else
    private static let controlSpacing: CGFloat = 12
    #endif

    private var controls: some View {
        HStack(spacing: Self.controlSpacing) {
            Menu {
                Button("Photos…", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
                Button("Image Files…", systemImage: "folder") { isPickingFiles = true }
            } label: {
                Label("Add Images", systemImage: "plus").labelStyle(.iconOnly).fingerSized()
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
                Button("Always Answer Like This…") { standingAnswer = message.draft.message }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tint)
                    .lineLimit(1)
            }
            if agent.state == .working, message.draft.isEmpty {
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
        #if os(iOS)
        // What makes these large enough for a finger comes out of the empty space around them.
        .padding(.horizontal, -8)
        .padding(.top, -8)
        .padding(.bottom, -6)
        #endif
    }

    private struct RoundButton: ViewModifier {
        func body(content: Content) -> some View {
            content
                .labelStyle(.iconOnly)
                .quietButton()
                .font(.title)
        }
    }

    private var canSend: Bool { !message.draft.isEmpty && !message.isSending }

    private var canAnswerAlways: Bool {
        guard case .message = agent.request?.kind else { return false }
        return message.draft.images.isEmpty && message.draft.comments.isEmpty && canSend
    }

    private func send() {
        // Only a question can be answered in words. Anything else is a message for later.
        let requestID: String? = switch agent.request?.kind {
        case .message, .questions: agent.request?.id
        default: nil
        }
        message.send(answering: requestID, on: host)
        completion.close()
    }

    // MARK: Images and comments

    private var imageStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(message.draft.images) { image in
                    if let picture = Image(data: image.data) {
                        picture
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(alignment: .topTrailing) {
                                Button("Remove Image", systemImage: "xmark.circle.fill") { message.draft.images.removeAll { $0.id == image.id } }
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
            ForEach(message.draft.comments) { comment in
                Menu("\((comment.path as NSString).lastPathComponent), line \(comment.line): \(comment.text)") {
                    Button("Remove Comment", role: .destructive) { message.draft.comments.removeAll { $0.id == comment.id } }
                }
            }
            Divider()
            Button("Remove All Comments", role: .destructive) { message.draft.comments = [] }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.bubble")
                MenuLabel(title: message.draft.comments.count == 1 ? "1 comment on changes" : "\(message.draft.comments.count) comments on changes")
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
                    message.draft.images.append(.init(data: image))
                } else {
                    message.problem = ComposerImage.unreadable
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
        case .failure(let error): message.problem = error.localizedDescription
        }
    }
}
