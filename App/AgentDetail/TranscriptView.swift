import RedcarModel
import SwiftUI

/// The conversation, following its end until the person scrolls away.
struct TranscriptView: View {
    let host: HostModel
    let agent: Agent
    let model: TranscriptModel
    /// Brings the composer into use, after a queued message went back there.
    var compose: () -> Void

    private static let end = "end-of-conversation"
    private nonisolated static let content = "conversation"
    @State private var isScrolling = false
    @State private var follower = BottomFollower()
    @State private var position = ScrollPosition()
    @State private var topInset: CGFloat = 0
    @State private var showsJump = false
    @State private var isTakingBack = false

    var body: some View {
        if let problem = host.transcriptProblems[agent.id] {
            ContentUnavailableView {
                Label("Couldn’t load the conversation", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await host.loadTranscript(agent.id) } }
            }
        } else if let rows = shownRows {
            if rows.isEmpty && agent.queuedMessages.isEmpty {
                empty
            } else {
                conversation(rows)
            }
        } else {
            ProgressView("Loading the conversation…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// What the card below the conversation asks isn't repeated at the end of it.
    private var shownRows: [TranscriptRow]? {
        guard let rows = model.rows, case .milestone? = rows.last?.content else { return model.rows }
        return switch agent.request?.kind {
        case .questions, .plan: rows.dropLast()
        default: rows
        }
    }

    private func takeBack(_ text: String) {
        isTakingBack = true
        Task {
            if await host.takeBack(text, from: agent.id) { compose() }
            isTakingBack = false
        }
    }

    private func conversation(_ rows: [TranscriptRow]) -> some View {
        let opening = model.hasEarlier ? nil : TranscriptRow.opening(of: rows)
        let first = rows.first?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.hasEarlier { earlier }
                    ForEach(rows) { row in
                        TranscriptRowView(row: row, startedAgent: row.id == opening, model: model) { follower.hold() }
                            .onGeometryChange(for: BottomFollower.Place.self) { geometry in
                                .init(top: geometry.frame(in: .named(Self.content)).minY, firstRow: first)
                            } action: { place in
                                if let offset = follower.offsetToStay(with: row.id, at: place) { position.scrollTo(y: offset + topInset) }
                            }
                            .onDisappear { follower.forget(row.id) }
                    }
                    // A running tool says what is going on by itself.
                    if agent.state == .working && rows.last?.isRunning != true || agent.isGettingItsProject { WorkingLine(activity: agent.activity) }
                    ForEach(Array(agent.queuedMessages.enumerated()), id: \.offset) { _, text in
                        QueuedMessage(text: text) { takeBack(text) }.disabled(isTakingBack)
                    }
                    Color.clear.frame(height: 12).id(Self.end)
                }
                .readingColumn()
                .padding(.top, 12)
                .coordinateSpace(.named(Self.content))
            }
            #if os(iOS)
            .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            #endif
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollPosition($position)
            .onScrollPhaseChange { _, phase in isScrolling = phase != .idle }
            .onScrollGeometryChange(for: BottomFollower.Position.self) { geometry in
                let end = geometry.contentSize.height + geometry.contentInsets.bottom
                // Short conversations never reach the end of the view.
                let isShort = geometry.contentSize.height <= geometry.visibleRect.height - geometry.contentInsets.top - geometry.contentInsets.bottom
                return .init(offset: geometry.visibleRect.minY, distanceToEnd: isShort ? 0 : end - geometry.visibleRect.maxY, topInset: geometry.contentInsets.top, firstRow: first)
            } action: { _, new in
                if topInset != new.topInset { topInset = new.topInset }
                if let offset = follower.offsetToStay(at: new) { position.scrollTo(y: offset + new.topInset) }
                if follower.moved(to: new, isScrolling: isScrolling) { proxy.scrollTo(Self.end, anchor: .bottom) }
                if showsJump == follower.isFollowing { showsJump = !follower.isFollowing }
            }
            .onChange(of: model.target) { _, target in
                guard let target else { return }
                follower.hold()
                proxy.scrollTo(target, anchor: .center)
                model.target = nil
            }
            .overlay(alignment: .bottom) {
                if showsJump {
                    Button("Jump to Latest", systemImage: "arrow.down") {
                        follower.resume()
                        showsJump = false
                        proxy.scrollTo(Self.end, anchor: .bottom)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .padding(.bottom, 10)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsJump)
        }
        .environment(\.highlightedText, model.query)
    }

    /// Above the first row, while a long conversation is still arriving from another Mac.
    @ViewBuilder private var earlier: some View {
        HStack(spacing: 8) {
            if host.hasWholeTranscript(agent.id) || host.isLoadingTranscript(agent.id) {
                ProgressView().controlSize(.small)
                Text("Loading earlier messages…")
            } else {
                Text("Earlier messages haven’t arrived.")
                Button("Try Again") { Task { await host.loadTranscript(agent.id) } }.buttonStyle(.borderless)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var empty: some View {
        switch agent.state {
        case .queued where agent.isGettingItsProject:
            ContentUnavailableView {
                Label { Text(agent.activity) } icon: { ProgressView() }
            } description: {
                Text(agent.place == nil ? "The agent starts there as soon as it’s found." : "The agent starts there when that’s done.")
            }
        case .queued:
            ContentUnavailableView("In the queue", systemImage: Agent.State.queued.symbol, description: Text("This agent starts when another one finishes."))
        case .waiting where agent.isAskingToStart:
            ContentUnavailableView("Not started yet", systemImage: Agent.State.waiting.symbol, description: Text(agent.place == nil ? "It starts when you say where." : "It starts when you say so."))
        case .working:
            ProgressView("Starting Claude Code…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            ContentUnavailableView("Nothing here", systemImage: "text.bubble", description: Text("This agent has no saved conversation."))
        }
    }
}

extension View {
    /// Keeps lines short enough to read, centred in wide windows.
    func readingColumn() -> some View {
        frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
    }
}

private struct WorkingLine: View {
    let activity: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(activity)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .font(.callout)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Working. \(activity)")
    }
}

private struct QueuedMessage: View {
    @Environment(\.isEnabled) private var isEnabled
    let text: String
    let takeBack: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Label("Queued", systemImage: Agent.State.queued.symbol)
                Button("Take Back", action: takeBack)
                    .quietButton()
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
                    .fontWeight(.medium)
                    .help("Remove this message from the queue and edit it")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            #if os(iOS)
            .padding(.vertical, -10)
            #endif
            Text(text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator, style: .init(lineWidth: 1, dash: [4, 3])))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .padding(.vertical, 8)
    }
}
