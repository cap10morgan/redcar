import RedcarModel
import SwiftUI

/// Every agent, grouped by state. Where there is room, the chosen one is open beside the list.
struct AgentsScreen: View {
    @Environment(AppModel.self) private var model
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif

    var body: some View {
        #if os(macOS)
        HSplitView {
            AgentsList(opensInPlace: false).frame(minWidth: 260, idealWidth: 330, maxWidth: 460)
            detail.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
        }
        #else
        if widthClass == .compact {
            AgentsList(opensInPlace: true)
        } else {
            // Two bars side by side, so the conversation has room for its own title and buttons.
            HStack(spacing: 0) {
                NavigationStack {
                    AgentsList(opensInPlace: false)
                        .navigationTitle("Agents")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { NewAgentButton() }
                }
                .frame(width: 320)
                Divider().ignoresSafeArea()
                NavigationStack { detail.navigationBarTitleDisplayMode(.inline) }
            }
        }
        #endif
    }

    @ViewBuilder private var detail: some View {
        if let ref = model.selectedAgent {
            OpenAgentView(ref: ref).id(ref)
        } else {
            ContentUnavailableView("No Agent Selected", systemImage: "bubble.left.and.bubble.right", description: Text("Choose an agent to see its conversation."))
        }
    }
}

/// An agent's conversation, or why it can't be shown.
struct OpenAgentView: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.appearsActive) private var isInFront
    #else
    @Environment(\.scenePhase) private var phase
    private var isInFront: Bool { phase == .active }
    #endif
    let ref: AppModel.AgentRef

    var body: some View {
        if let (host, agent) = model.resolve(ref) {
            AgentDetail(host: host, agentID: agent.id)
                .onChange(of: agent.isUnread && isInFront, initial: true) { _, isSeen in
                    if isSeen { host.run(.markRead(agent.id)) }
                }
        } else {
            ContentUnavailableView("This Agent Is Gone", systemImage: "bubble.left.and.bubble.right", description: Text("It was removed, or its Mac isn’t connected."))
        }
    }
}

private struct AgentsList: View {
    @Environment(AppModel.self) private var model
    /// Push the conversation instead of selecting it, on iPhone.
    let opensInPlace: Bool
    @State private var search = ""
    @State private var showsEarlier = false

    var body: some View {
        @Bindable var model = model
        let groups = AgentGroups(model, search: search)
        Group {
            if groups.isEmpty, search.isEmpty {
                ContentUnavailableView {
                    Label { Text("No agents yet").fontDesign(.serif) } icon: { Image(systemName: "bubble.left.and.bubble.right") }
                } description: {
                    Text("Start one yourself, or turn on a trigger and Redcar starts them for you.")
                } actions: {
                    Button("New Agent…") { model.isStartingAgent = true }.buttonStyle(.borderedProminent)
                    Button("Go to Triggers") { model.screen = .triggers }
                }
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                List(selection: opensInPlace ? nil : $model.selectedAgent) {
                    ForEach(groups.current, id: \.state) { group in
                        Section {
                            ForEach(group.agents, id: \.agent.id, content: row)
                        } header: {
                            Text(group.state.title)
                        }
                        .listSectionSeparator(.hidden)
                    }
                    if !groups.earlier.isEmpty {
                        Section {
                            if showsEarlier || !search.isEmpty { ForEach(groups.earlier, id: \.agent.id, content: row) }
                        } header: {
                            Button { withAnimation { showsEarlier.toggle() } } label: {
                                HStack(spacing: 4) {
                                    Text("Earlier (\(groups.earlier.count))")
                                    Image(systemName: "chevron.right")
                                        .imageScale(.small)
                                        .rotationEffect(.degrees(showsEarlier || !search.isEmpty ? 90 : 0))
                                        .accessibilityHidden(true)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(showsEarlier ? "Expanded" : "Collapsed")
                        }
                    }
                }
            }
        }
        #if os(macOS)
        // The window's toolbar belongs to the open conversation.
        .safeAreaInset(edge: .top, spacing: 0) {
            TextField("Search agents", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        #else
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search agents")
        #endif
    }

    private func row(_ item: AgentGroups.Item) -> some View {
        AgentListRow(item: item, opensInPlace: opensInPlace)
    }
}

private struct AgentListRow: View {
    @Environment(ShellModel.self) private var shell
    let item: AgentGroups.Item
    let opensInPlace: Bool

    var body: some View {
        let (host, agent) = item
        let ref = AppModel.AgentRef(host: host.id, agent: agent.id)
        Group {
            if opensInPlace {
                NavigationLink(value: ref) { AgentRow(host: host, agent: agent) }
            } else {
                AgentRow(host: host, agent: agent).padding(.vertical, 4)
            }
        }
        .tag(ref)
        .contextMenu { AgentActions(host: host, agent: agent) }
        .swipeActions(edge: .leading) {
            if agent.isUnread {
                Button("Read", systemImage: "envelope.open") { host.run(.markRead(agent.id)) }.tint(.blue)
            }
            if agent.canResume {
                Button("Resume", systemImage: "play.fill") { host.run(.resume(agent.id)) }.tint(.gray)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "trash") { shell.removing = ref }.tint(.red)
            if agent.canStop {
                Button("Stop", systemImage: "stop.fill") { host.run(.stop(agent.id)) }.tint(.gray)
            }
        }
    }
}

/// Agents sorted into the list's sections.
struct AgentGroups {
    typealias Item = (host: HostModel, agent: Agent)

    var current: [(state: Agent.State, agents: [Item])] = []
    /// Ended a while ago and already looked at.
    var earlier: [Item] = []
    var isEmpty: Bool { current.isEmpty && earlier.isEmpty }

    @MainActor
    init(_ model: AppModel, search: String, now: Date = .now) {
        for state in Agent.State.allCases {
            let agents = model.agents(in: state).filter { Self.matches($0.agent, search) }
            let old = agents.filter { Self.isOld($0.agent, now: now) }
            let recent = agents.filter { !Self.isOld($0.agent, now: now) }
            if !recent.isEmpty { current.append((state, recent)) }
            earlier += old
        }
        earlier.sort { $0.agent.updatedAt > $1.agent.updatedAt }
    }

    static func isOld(_ agent: Agent, now: Date) -> Bool {
        let hasEnded = agent.state == .finished || agent.state == .failed || agent.state == .stopped
        return hasEnded && !agent.isUnread && now.timeIntervalSince(agent.updatedAt) > 24 * 60 * 60
    }

    static func matches(_ agent: Agent, _ search: String) -> Bool {
        let text = [agent.title, agent.activity, AgentRowWords.why(agent), agent.projectName, agent.branch ?? "", agent.pullRequest.map { "#\($0.number)" } ?? "", agent.state.title].joined(separator: " ")
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains($0) }
    }
}
