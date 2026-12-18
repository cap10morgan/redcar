import RedcarCore
import SwiftUI

/// A chat with Claude Code, drawn natively: messages, tool calls, and permission prompts.
struct ChatWindow: View {
    static let id = "chat"

    @Environment(RedcarEngine.self) private var engine
    let chatID: ChatSession.ID?

    var body: some View {
        if let chat = chatID.flatMap(engine.chat(id:)) {
            ChatView(chat: chat)
                .navigationTitle(chat.title)
                .navigationSubtitle(chat.workingDirectory.path)
                .frame(minWidth: 480, minHeight: 400)
        } else {
            // Windows restored after a relaunch point at chats that no longer exist.
            ContentUnavailableView("This chat has ended", systemImage: "bubble.left.and.bubble.right")
                .frame(minWidth: 480, minHeight: 400)
        }
    }
}

private struct ChatView: View {
    let chat: ChatSession
    @State private var draft = ""
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(chat.entries) { entry in
                            ChatEntryView(entry: entry).id(entry.id)
                        }
                        if chat.isWorking && chat.pendingPermissions.isEmpty {
                            ProgressView().controlSize(.small).id("working")
                        }
                    }
                    .padding()
                    .textSelection(.enabled)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: chat.entries.count) {
                    if let last = chat.entries.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if let request = chat.pendingPermissions.first {
                PermissionCard(request: request, chat: chat)
            }
            Divider()
            composer
        }
        .onAppear { composerFocused = true }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message Claude", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($composerFocused)
                .onSubmit(send)
            if chat.isWorking {
                Button("Stop", systemImage: "stop.circle.fill", action: chat.interrupt)
                    .labelStyle(.iconOnly)
                    .help("Stop Claude's current turn")
            }
            Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                .labelStyle(.iconOnly)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
        }
        .buttonStyle(.borderless)
        .font(.title3)
        .padding(12)
    }

    private func send() {
        chat.send(draft)
        draft = ""
    }
}

private struct PermissionCard: View {
    let request: PermissionRequest
    let chat: ChatSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Claude wants to use \(request.toolName)", systemImage: "hand.raised")
                .font(.headline)
            if !request.summary.isEmpty {
                Text(request.summary)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(8)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Deny") { chat.answer(request, allow: false) }
                    .keyboardShortcut(.cancelAction)
                Button("Allow") { chat.answer(request, allow: true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12))
    }
}

private struct ChatEntryView: View {
    let entry: RunEntry

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                Text(entry.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            }
        case .text, .result(isError: false):
            Text(markdown(entry.text))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .toolUse(let name):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "wrench.and.screwdriver").foregroundStyle(.secondary)
                Text(name).bold()
                Text(entry.text).lineLimit(2).foregroundStyle(.secondary)
            }
            .font(.system(.callout, design: .monospaced))
        case .toolResult(let isError):
            // Full output lives in the transcript; a glance is enough here.
            Text(entry.text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(isError ? Color.red : Color.secondary)
                .lineLimit(3)
                .padding(.leading, 22)
        case .note:
            Text(entry.text).font(.caption).foregroundStyle(.secondary)
        case .error, .result(isError: true):
            Label(entry.text, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}
