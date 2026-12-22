import RedcarModel
import SwiftUI

/// One agent: its conversation, what it needs, and what it changed.
struct AgentDetail: View {
    let host: HostModel
    let agentID: Agent.ID

    var body: some View {
        if let agent = host.agent(agentID) {
            AgentPage(host: host, agent: agent)
                // Each agent has its own draft, scroll position and open tab.
                .id(AppModel.AgentRef(host: host.id, agent: agentID))
        } else if host.connection == .connecting {
            ProgressView("Connecting to \(host.state.host.name)…")
        } else {
            ContentUnavailableView("This agent is gone", systemImage: "person.crop.circle.badge.xmark", description: Text("It was removed from \(host.state.host.name)."))
        }
    }
}

private struct AgentPage: View {
    let host: HostModel
    let agent: Agent

    enum Tab: Hashable { case conversation, changes }

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Tab.conversation
    @State private var transcript = TranscriptModel()
    @State private var changes = ChangesModel()
    @State private var draft = AgentDraft()
    @State private var hasLoadedDraft = false
    @State private var isComposing = false
    @State private var showsInfo = false
    @State private var isShipping = false
    @State private var height: CGFloat = 600
    @State private var isRemoving = false
    @State private var isRenaming = false
    @State private var newTitle = ""

    private var isCompact: Bool { sizeClass == .compact }

    var body: some View {
        Group {
            switch tab {
            case .conversation:
                TranscriptView(host: host, agent: agent, model: transcript, takeBack: takeBack)
            case .changes:
                ChangesView(host: host, agent: agent, model: changes, draft: $draft) { isShipping = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .top, spacing: 0) { header }
        .safeAreaBar(edge: .bottom, spacing: 0) { footer }
        // In steps, because the card's limit depends on this and can change it.
        .onGeometryChange(for: CGFloat.self) { ($0.size.height / 100).rounded(.down) * 100 } action: { height = $0 }
        .navigationTitle(agent.title)
        #if os(macOS)
        .navigationSubtitle(agent.projectName)
        .onExitCommand(perform: escape)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 320)
        #endif
        .toolbar { toolbar }
        .inspector(isPresented: $showsInfo) {
            AgentInfo(host: host, agent: agent)
                .inspectorColumnWidth(min: 250, ideal: 290, max: 380)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShipping) { ShipSheet(host: host, agent: agent) }
        .alert("Rename Agent", isPresented: $isRenaming) {
            TextField("Title", text: $newTitle)
            Button("Rename") {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { host.run(.retitle(agent.id, title)) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove “\(agent.title)”?", isPresented: $isRemoving, titleVisibility: .visible) {
            if agent.workingPath != agent.projectPath {
                Button("Remove and Delete Its Worktree", role: .destructive) { host.run(.remove(agent.id, deletingWorktree: true)) }
                Button("Remove, Keep the Worktree", role: .destructive) { host.run(.remove(agent.id, deletingWorktree: false)) }
            } else {
                Button("Remove", role: .destructive) { host.run(.remove(agent.id, deletingWorktree: false)) }
            }
        } message: {
            Text(agent.workingPath != agent.projectPath
                ? "The conversation leaves Redcar. A worktree with uncommitted or unpushed work is never deleted."
                : "The conversation leaves Redcar. Your files stay as they are.")
        }
        .background { shortcuts }
        .environment(\.openURL, OpenURLAction(handler: openLink))
        .background { TranscriptFeed(host: host, agentID: agent.id, model: transcript) }
        .onChange(of: agent.isUnread, initial: true) { _, isUnread in
            if isUnread { host.run(.markRead(agent.id)) }
        }
        .onAppear(perform: loadDraft)
        .onDisappear {
            saveDraft()
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveDraft() } }
        .task(id: draft) {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { saveDraft() }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .lost = host.connection {
                Label("Not connected to \(host.state.host.name). This is the last Redcar heard.", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    state
                    why.lineLimit(1)
                    Spacer(minLength: 12)
                    place
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        state
                        Spacer(minLength: 8)
                        if let pull = agent.pullRequest { pullRequest(pull) }
                    }
                    why.lineLimit(2)
                }
            }
            if isCompact { tabs.frame(maxWidth: .infinity) }
            if transcript.isFinding { FindBar(model: transcript) }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var state: some View {
        Label {
            Text(agent.state.title).fontWeight(.medium)
        } icon: {
            Image(systemName: agent.state.symbol)
        }
        .foregroundStyle(agent.state.color)
        .fixedSize()
    }

    @ViewBuilder private var why: some View {
        if case .trigger(_, let name, let event, let url) = agent.reason {
            if let url {
                Link(destination: url) { Text("\(event) \(Image(systemName: "arrow.up.right"))").multilineTextAlignment(.leading) }
                    .foregroundStyle(.secondary)
                    .help("Started by “\(name)”. Open \(url.absoluteString)")
            } else {
                Text(event).foregroundStyle(.secondary).help("Started by “\(name)”")
            }
        } else {
            Text(AgentWords.reason(agent.reason)).foregroundStyle(.secondary)
        }
    }

    private var place: some View {
        HStack(spacing: 14) {
            if let used = agent.contextUsed {
                Text("\(used, format: .percent.precision(.fractionLength(0))) context")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("How much of what Claude can keep in mind is used")
            }
            if let branch = agent.branch {
                Label(branch, systemImage: "arrow.triangle.branch")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help("Branch")
            }
            if let pull = agent.pullRequest { pullRequest(pull) }
        }
    }

    private func pullRequest(_ pull: Agent.PullRequest) -> some View {
        Link(destination: pull.url) { Label("#\(String(pull.number))", systemImage: "arrow.triangle.pull") }
            .fixedSize()
            .help("Open pull request")
            .accessibilityLabel("Pull request \(pull.number)")
    }

    private var tabs: some View {
        Picker("Show", selection: $tab) {
            Text("Conversation").tag(Tab.conversation)
            Text(changesTitle).tag(Tab.changes)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var changesTitle: String {
        guard let count = agent.changes, count.files > 0 else { return "Changes" }
        return "Changes (\(count.files))"
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if agent.limitedUntil != nil || agent.state == .stopped || agent.state == .failed {
                // Checked again every minute, for when the limit passes.
                TimelineView(.everyMinute) { context in notice(at: context.date) }
            }
            if showsCard {
                FittingScrollView(maxHeight: max(180, height * 0.55)) {
                    RequestCard(host: host, agent: agent, onLeftover: takeBack).padding(14)
                }
                .background(.background, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.brass.opacity(0.55)))
            }
            if !isStartRequest {
                Composer(host: host, agent: agent, draft: $draft, isFocused: $isComposing, onEscape: escape)
            }
        }
        .readingColumn()
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    @ViewBuilder private func notice(at now: Date) -> some View {
        if let until = agent.limitedUntil, until > now {
            Label("Claude’s usage limit was reached. It can carry on after \(until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened)).", systemImage: "hourglass")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if agent.state == .stopped || agent.state == .failed {
            HStack {
                Text(agent.state == .failed ? agent.outcome ?? agent.activity : "Stopped. Resume to carry on where it left off, or reply.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Resume") { host.run(.resume(agent.id)) }
                    .buttonStyle(.bordered)
            }
            .font(.callout)
        }
    }

    private var isStartRequest: Bool {
        if case .start = agent.request?.kind { true } else { false }
    }

    /// A question asked in plain words is already the last thing in the conversation, and the composer answers it.
    private var showsCard: Bool {
        switch agent.request?.kind {
        case nil: false
        case .message: tab == .changes
        default: true
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !isCompact {
            ToolbarItem(placement: .principal) { tabs.fixedSize() }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu("Actions", systemImage: "ellipsis") { actions }
                .menuIndicator(.hidden)
            Button("Info", systemImage: "info.circle") { showsInfo.toggle() }
                .help("Show or hide details")
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            switch agent.state {
            case .working: Button("Stop", systemImage: "stop.fill") { host.run(.interrupt(agent.id)) }
            case .waiting, .queued: Button("Stop", systemImage: "stop.fill") { host.run(.stop(agent.id)) }
            case .stopped, .failed: Button("Resume", systemImage: "play.fill") { host.run(.resume(agent.id)) }
            case .finished: EmptyView()
            }
            Button("Commit and Push…", systemImage: "arrow.up.doc") { isShipping = true }
        }
        Section {
            Button("Find in Conversation", systemImage: "magnifyingglass", action: find)
            Button("Rename…", systemImage: "pencil") {
                newTitle = agent.title
                isRenaming = true
            }
        }
        #if os(macOS)
        if host.isLocal { localActions }
        #endif
        Section {
            if let branch = agent.branch {
                Button("Copy Branch Name", systemImage: "arrow.triangle.branch") { Clipboard.copy(branch) }
            }
            Button("Remove…", systemImage: "trash", role: .destructive) { isRemoving = true }
        }
    }

    #if os(macOS)
    private var localActions: some View {
        Section {
            appMenu("Open in Editor", symbol: "curlybraces", apps: LocalActions.editors)
            appMenu("Open in Terminal", symbol: "terminal", apps: LocalActions.terminals)
            Button("Continue in Claude Code", systemImage: "arrow.turn.down.right") {
                attempt { try await LocalActions.continueInClaudeCode(agent, claude: host.state.settings.claudePath) }
            }
            // Two Claude Codes in one conversation would write over each other.
            .disabled(agent.claudeSession == nil || agent.state == .working)
            Button("Reveal in Finder", systemImage: "folder") { attempt { try LocalActions.reveal(agent.workingPath) } }
        }
    }

    @ViewBuilder private func appMenu(_ title: String, symbol: String, apps: [LocalActions.FolderApp]) -> some View {
        if apps.count == 1, let app = apps.first {
            Button(title, systemImage: symbol) { attempt { try await LocalActions.open(agent.workingPath, with: app) } }
        } else if !apps.isEmpty {
            Menu(title, systemImage: symbol) {
                ForEach(apps) { app in Button(app.name) { attempt { try await LocalActions.open(agent.workingPath, with: app) } } }
            }
        }
    }

    private func attempt(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { host.problem = error.localizedDescription } }
    }
    #endif

    // MARK: Behaviour

    /// Shortcuts for things that live in menus, which only listen while they are open.
    private var shortcuts: some View {
        Group {
            Button("Find in Conversation", action: find).keyboardShortcut("f")
            Button("Find Next") { transcript.step(1) }.keyboardShortcut("g").disabled(!transcript.isFinding)
            Button("Find Previous") { transcript.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!transcript.isFinding)
            Button("Info") { showsInfo.toggle() }.keyboardShortcut("i", modifiers: [.command, .option])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func find() {
        tab = .conversation
        transcript.isFinding = true
    }

    private func escape() {
        if transcript.isFinding { transcript.isFinding = false } else if agent.state == .working { host.run(.interrupt(agent.id)) }
    }

    private func takeBack(_ text: String) {
        draft.text = draft.text.isEmpty ? text : draft.text + "\n" + text
        isComposing = true
    }

    private func loadDraft() {
        guard !hasLoadedDraft else { return }
        draft = DraftStorage.standard.load(host: host.id, agent: agent.id)
        hasLoadedDraft = true
        #if os(macOS)
        isComposing = true
        #endif
    }

    private func saveDraft() {
        guard hasLoadedDraft else { return }
        DraftStorage.standard.save(draft, host: host.id, agent: agent.id)
    }

    /// Claude's links can say anything. Web pages open; files on this Mac are only shown in Finder.
    private func openLink(_ url: URL) -> OpenURLAction.Result {
        if let scheme = url.scheme?.lowercased(), scheme != "file" {
            return ["https", "http", "mailto"].contains(scheme) ? .systemAction : .discarded
        }
        #if os(macOS)
        if host.isLocal {
            let folder = URL(filePath: agent.workingPath, directoryHint: .isDirectory)
            attempt { try LocalActions.reveal(URL(filePath: url.path(percentEncoded: false), relativeTo: folder).path) }
            return .handled
        }
        #endif
        return .discarded
    }
}

/// Passes the conversation on to its model. A view of its own, so that streaming doesn't redraw the page.
private struct TranscriptFeed: View {
    let host: HostModel
    let agentID: Agent.ID
    let model: TranscriptModel

    var body: some View {
        Color.clear
            .task {
                await host.openTranscript(agentID)
                // Nil only if it couldn't be loaded, and then an alert says so.
                if host.transcripts[agentID] == nil { model.show([]) }
            }
            .onChange(of: host.transcripts[agentID], initial: true) { _, items in
                if let items { model.show(items) }
            }
            .onDisappear { host.closeTranscript(agentID) }
    }
}

/// Find in conversation.
private struct FindBar: View {
    @Bindable var model: TranscriptModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in conversation", text: $model.query)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { model.step(-1) }
            if !model.query.isEmpty {
                Text(model.matches.isEmpty ? "Not found" : "\(model.matchPosition ?? 0) of \(model.matches.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button("Previous", systemImage: "chevron.up") { model.step(-1) }
                .disabled(model.matches.isEmpty)
            Button("Next", systemImage: "chevron.down") { model.step(1) }
                .disabled(model.matches.isEmpty)
            Button("Done") { model.isFinding = false }
                .labelStyle(.titleOnly)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quietFill, in: .rect(cornerRadius: 9))
        .onAppear { isFocused = true }
    }
}
