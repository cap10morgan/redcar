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
        } else {
            // Only a host that is there can say that it doesn't have the agent.
            switch host.connection {
            case .connecting:
                ProgressView("Connecting to \(host.state.host.name)…")
            case .lost(let reason):
                ContentUnavailableView("Can’t reach \(host.state.host.name)", systemImage: "wifi.exclamationmark", description: Text("\(reason.asSentence) Redcar keeps trying."))
            case .notAllowed(let reason):
                ContentUnavailableView("Can’t reach \(host.state.host.name)", systemImage: "lock", description: Text(reason))
            case .connected:
                ContentUnavailableView("This agent is gone", systemImage: "person.crop.circle.badge.xmark", description: Text("It was removed from \(host.state.host.name)."))
            }
        }
    }
}

private struct AgentPage: View {
    let host: HostModel
    let agent: Agent

    enum Tab: Hashable { case conversation, changes }

    @Environment(AppModel.self) private var app
    @Environment(ShellModel.self) private var shell
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var pageID = UUID()
    @State private var tab = Tab.conversation
    @State private var transcript = TranscriptModel()
    @State private var changes = ChangesModel()
    @State private var isComposing = false
    @State private var showsInfo = false
    /// To be opened once Info, a sheet on an iPhone, no longer covers everything.
    @State private var wantedTrigger: Trigger.ID?
    @State private var wantsToStartOver = false
    @State private var isShipping = false
    @State private var isStartingOver = false
    /// To be opened once the chooser is closed.
    @State private var startedOver: Agent.ID?
    @State private var height: CGFloat = 600
    @State private var headerHeight: CGFloat = 60
    @State private var composerHeight: CGFloat = 90
    @State private var asideHeight: CGFloat = 0
    /// Someone is writing on the card, or a comment on the changes.
    @State private var isAnswering = false
    @State private var isCommenting = false
    @State private var isRenaming = false
    @State private var newTitle = ""

    private var isCompact: Bool { sizeClass == .compact }
    /// An iPhone on its side.
    private var isShort: Bool { heightClass == .compact }
    /// There is room for the card or the message box, but not for both.
    private var isTight: Bool { isShort || typeSize.isAccessibilitySize }
    private var message: MessageModel { host.message(to: agent.id) }

    var body: some View {
        Group {
            // Without a folder there are no changes.
            switch agent.folder == nil ? .conversation : tab {
            case .conversation:
                TranscriptView(host: host, agent: agent, model: transcript) { isComposing = true }
            case .changes:
                ChangesView(host: host, agent: agent, model: changes, draft: Bindable(message).draft) { isShipping = true }
            }
        }
        .onPreferenceChange(IsWriting.self) { [$isCommenting] in $isCommenting.wrappedValue = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The whole page, so that nobody can miss it. The bar in the header says what the colour means.
        .background { if agent.hasUnpushedWork { Color.unpushedPage.ignoresSafeArea() } }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                header
                UnpushedBar(agent: agent, isCompact: isCompact) { isShipping = true }
            }
            // As the system does with its own bars: what is said and asked needs the room.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { headerHeight = $0 }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            footer.onPreferenceChange(IsWriting.self) { [$isAnswering] in $isAnswering.wrappedValue = $0 }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        .scrollDismissesKeyboard(.interactively)
        #if os(macOS)
        // The window's title is above the list, so this page has its own.
        .onExitCommand(perform: escape)
        .frame(minWidth: 400, minHeight: 320)
        #else
        .navigationTitle(agent.title)
        .navigationBarTitleDisplayMode(.inline)
        // Going to the changes is to read them.
        .onChange(of: tab) { if tab == .changes { isComposing = false } }
        #endif
        .inspector(isPresented: $showsInfo) {
            AgentInfo(host: host, agent: agent) { trigger in
                if isCompact { wantedTrigger = trigger; showsInfo = false } else { app.open(trigger: trigger, on: host.id) }
            } startOver: {
                if isCompact { wantsToStartOver = true; showsInfo = false } else { isStartingOver = true }
            }
            .onDisappear {
                if let wantedTrigger { app.open(trigger: wantedTrigger, on: host.id) }
                wantedTrigger = nil
                if wantsToStartOver { isStartingOver = true }
                wantsToStartOver = false
            }
                .inspectorColumnWidth(min: 250, ideal: 290, max: 380)
                .presentationDetents([.medium, .large])
        }
        // After the inspector: an iPad leaves out the toolbar of what is inside one.
        .toolbar { toolbar }
        .sheet(isPresented: $isShipping) { ShipSheet(host: host, agent: agent) }
        .sheet(isPresented: $isStartingOver) {
            if let startedOver { app.open(startedOver, on: host.id) }
            startedOver = nil
        } content: {
            ProjectChooser(host: host, title: "Another Project", confirm: "Start Over", except: agent.place, consequence: { PlaceWords.startingOver(in: $0, here: host.here) }) { place, isUnsure in
                if case .agent(let id) = try await host.perform(.startOver(agent.id, in: place), whenUnsure: isUnsure) { startedOver = id }
            }
        }
        .alert("Rename Agent", isPresented: $isRenaming) {
            TextField("Title", text: $newTitle)
            Button("Rename") {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { host.run(.retitle(agent.id, title)) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .modifier(SafeLinks())
        .environment(\.linkFolder, LinkFolder(agent, on: host))
        .background { TranscriptFeed(host: host, agentID: agent.id, model: transcript) }
        .onAppear {
            #if os(macOS)
            isComposing = true
            #endif
        }
        .onAppear {
            shell.page = PageActions(id: pageID, find: find, step: { if transcript.isFinding { transcript.step($0) } }, toggleInfo: { showsInfo.toggle() })
        }
        .onDisappear {
            message.save()
            // The next page may be there already.
            if shell.page?.id == pageID { shell.page = nil }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { message.save() } }
        .onChange(of: host.leftovers[agent.id], initial: true) { _, leftover in
            guard let leftover else { return }
            host.leftovers[agent.id] = nil
            if !leftover.isUnconfirmed { isComposing = true }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(macOS)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(agent.title)
                    .font(.headline)
                    .help(agent.title)
                    .accessibilityAddTraits(.isHeader)
                if let place = agent.place { Text(place.name).foregroundStyle(.secondary).layoutPriority(1) }
            }
            .lineLimit(1)
            #endif
            if host.trouble != nil {
                Label("Not connected to \(host.state.host.name). This is the last Redcar heard.", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if isShort {
                // Beside a keyboard there is no room even for one line.
                if !isWriting { shortFacts }
            } else {
                facts
                if isCompact, agent.folder != nil { tabs.frame(maxWidth: .infinity) }
            }
            if transcript.isFinding { FindBar(model: transcript) }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var facts: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                state
                why.lineLimit(2)
                if let pull = agent.pullRequest { pullRequest(pull) }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    state.fixedSize()
                    why.lineLimit(1)
                    Spacer(minLength: 12)
                    place
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        state.fixedSize()
                        Spacer(minLength: 8)
                        if let pull = agent.pullRequest { pullRequest(pull) }
                    }
                    why.lineLimit(2)
                }
            }
        }
    }

    private var shortFacts: some View {
        HStack(spacing: 14) {
            state.layoutPriority(1)
            why
            Spacer(minLength: 0)
            if let pull = agent.pullRequest { pullRequest(pull) }
            if isCompact, agent.folder != nil { tabs.fixedSize() }
        }
        .lineLimit(1)
    }

    private var isWriting: Bool { isComposing || isAnswering || isCommenting }

    private var state: some View {
        Label {
            Text(agent.state.title).fontWeight(.medium)
        } icon: {
            Image(systemName: agent.state.symbol)
        }
        .foregroundStyle(agent.state.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(agent.state.title)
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
            if showsAsides {
                FittingScrollView(maxHeight: asideLimit) { asides }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { asideHeight = $0 }
            }
            if agent.limitedUntil != nil || agent.state == .stopped || agent.state == .failed {
                // Checked again every minute, for when the limit passes.
                TimelineView(.everyMinute) { context in notice(at: context.date) }
            }
            if showsCard, !(isTight && isComposing && showsComposer) {
                AtMost(height: cardLimit) {
                    RequestCard(host: host, agent: agent, showsLeftover: false).padding(14)
                }
                .environment(\.cardRoom, isTight ? .tight : .limited)
                .background(.background, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.brass.opacity(0.55)))
            }
            if showsComposer {
                Composer(host: host, agent: agent, message: message, isFocused: $isComposing, onEscape: escape)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { composerHeight = $0 }
            }
        }
        .readingColumn()
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    /// What is good to know, but must never push the bar about work that isn't pushed off the page.
    private var asides: some View {
        VStack(alignment: .leading, spacing: 10) {
            if agent.comesBack { comesBack }
            ForEach(message.unconfirmed) { one in
                UnconfirmedNote(unconfirmed: one, advice: "It wasn’t found in the conversation. Look there before you send it again.") {
                    message.putBack(one)
                    isComposing = true
                } discard: {
                    message.discard(one.id)
                }
            }
        }
    }

    private var showsAsides: Bool { (agent.comesBack || !message.unconfirmed.isEmpty) && asideLimit >= 40 }
    private var asideLimit: CGFloat { min(180, roomBelowHeader - (showsCard ? 140 : 40)) }

    private var comesBack: some View {
        HStack {
            Label(AgentRowWords.comesBack, systemImage: AgentRowWords.comesBackSymbol).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            // While it waits for an answer, Stop would drop its question too. The menu has it.
            if agent.state == .finished || agent.canResume {
                Button("Stop") { host.run(.stop(agent.id)) }.buttonStyle(.bordered)
            }
        }
        .font(.callout)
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

    /// A question asked in plain words is already the last thing in the conversation, and the composer answers it.
    private var showsCard: Bool {
        switch agent.request?.kind {
        case nil: false
        case .message: tab == .changes
        default: true
        }
    }

    /// Beside the keyboard there is room for one thing to write in, and where it is tight for this or the card.
    private var showsComposer: Bool {
        // Nobody would read it.
        if agent.isAskingToStart || agent.folder == nil { return false }
        #if os(iOS)
        if isAnswering || isCommenting || (isTight && showsCard && !isComposing) { return false }
        #endif
        return true
    }

    /// The conversation keeps some room, unless there is little or the keyboard is there for the card.
    private var cardLimit: CGFloat {
        let left = roomBelowHeader - (showsAsides ? asideHeight + 10 : 0)
        return max(60, isTight || (isAnswering && !showsComposer) ? left : min(left, height * 0.55))
    }

    private var roomBelowHeader: CGFloat { height - headerHeight - (showsComposer ? composerHeight + 10 : 0) - 18 }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !isCompact, agent.folder != nil {
            ToolbarItem(placement: .principal) { tabs.fixedSize() }
        }
        #if os(macOS)
        // Without anything in the middle the others would be on the left.
        if agent.folder == nil { ToolbarSpacer(.flexible) }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            Menu("Actions", systemImage: "ellipsis") { actions }
                .menuIndicator(.hidden)
            Button("Info", systemImage: "info.circle") { showsInfo.toggle() }
                .help("Show or hide details (⌥⌘I)")
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            switch agent.state {
            case .working: Button("Stop", systemImage: "stop.fill") { host.run(.interrupt(agent.id)) }
            case _ where agent.canStop: Button("Stop", systemImage: "stop.fill") { host.run(.stop(agent.id)) }
            default: EmptyView()
            }
            if agent.canResume { Button("Resume", systemImage: "play.fill") { host.run(.resume(agent.id)) } }
            if agent.folder != nil { Button("Commit and Push…", systemImage: "arrow.up.doc") { isShipping = true } }
            if agent.canStartOver { Button("Use Another Project…", systemImage: "folder.badge.questionmark") { isStartingOver = true } }
        }
        Section {
            Button("Find in Conversation", systemImage: "magnifyingglass", action: find).keyboardShortcut("f")
            Button("Rename…", systemImage: "pencil") {
                newTitle = agent.title
                isRenaming = true
            }
        }
        #if os(macOS)
        if host.isLocal, let folder = agent.folder { localActions(folder) }
        #endif
        Section {
            if let branch = agent.branch {
                Button("Copy Branch Name", systemImage: "arrow.triangle.branch") { Clipboard.copy(branch) }
            }
            Button("Remove…", systemImage: "trash", role: .destructive) { shell.removing = .init(host: host.id, agent: agent.id) }
        }
    }

    #if os(macOS)
    private func localActions(_ folder: String) -> some View {
        Section {
            appMenu("Open in Editor", symbol: "curlybraces", apps: LocalActions.editors, folder: folder)
            appMenu("Open in Terminal", symbol: "terminal", apps: LocalActions.terminals, folder: folder)
            Button("Continue in Claude Code", systemImage: "arrow.turn.down.right") {
                attempt {
                    // Two Claude Codes in one conversation would write over each other, and the one that
                    // did the last turn waits a while for more.
                    _ = try await host.perform(.stop(agent.id))
                    try await LocalActions.continueInClaudeCode(agent, claude: host.state.settings.claudePath)
                }
            }
            .disabled(!agent.canContinueElsewhere)
            Button("Reveal in Finder", systemImage: "folder") { attempt { try LocalActions.reveal(folder) } }
        }
    }

    @ViewBuilder private func appMenu(_ title: String, symbol: String, apps: [LocalActions.FolderApp], folder: String) -> some View {
        if apps.count == 1, let app = apps.first {
            Button(title, systemImage: symbol) { attempt { try await LocalActions.open(folder, with: app) } }
        } else if !apps.isEmpty {
            Menu(title, systemImage: symbol) {
                ForEach(apps) { app in Button(app.name) { attempt { try await LocalActions.open(folder, with: app) } } }
            }
        }
    }

    private func attempt(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { host.problem = error.localizedDescription } }
    }
    #endif

    // MARK: Behaviour

    private func find() {
        tab = .conversation
        transcript.isFinding = true
    }

    private func escape() {
        if transcript.isFinding { transcript.isFinding = false } else if agent.state == .working { host.run(.interrupt(agent.id)) }
    }
}

/// Passes the conversation on to its model. A view of its own, so that streaming doesn't redraw the page.
private struct TranscriptFeed: View {
    let host: HostModel
    let agentID: Agent.ID
    let model: TranscriptModel

    var body: some View {
        Color.clear
            .task { await host.openTranscript(agentID) }
            .onChange(of: host.transcripts[agentID], initial: true) { _, items in
                if let items { model.show(items, isWhole: host.hasWholeTranscript(agentID)) }
            }
            .onChange(of: host.hasWholeTranscript(agentID)) { _, isWhole in
                if let items = host.transcripts[agentID] { model.show(items, isWhole: isWhole) }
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
