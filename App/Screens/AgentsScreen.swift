import RedcarModel
import SwiftUI

/// Every agent, grouped by state. On a Mac the chosen one is open beside the list; on an iPhone
/// it is pushed. On an iPad `RootView` gives the list and the conversation a column each.
struct AgentsScreen: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(ShellModel.self) private var shell
    #endif

    var body: some View {
        #if os(macOS)
        if model.hosts.allSatisfy(\.state.agents.isEmpty) {
            NoAgentsView()
        } else {
            HSplitView {
                AgentsList(opensInPlace: false).frame(minWidth: 300, idealWidth: 330, maxWidth: 460, maxHeight: .infinity)
                Group { if shell.severalAgents.isEmpty { SelectedAgentView() } else { SeveralAgentsView() } }
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
            }
        }
        #else
        AgentsList(opensInPlace: true)
        #endif
    }
}

/// For the agents chosen together in the list.
struct RemoveSeveralButton: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        Button("Remove \(shell.severalAgents.count) Agents…", systemImage: "trash", role: .destructive) { shell.removingSeveral = .chosen(shell.severalAgents) }
    }
}

#if os(macOS)
private struct SeveralAgentsView: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        ContentUnavailableView {
            Label("\(shell.severalAgents.count) agents selected", systemImage: "square.stack")
        } actions: {
            RemoveSeveralButton()
        }
    }
}
#endif

private struct NoAgentsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label { Text("No agents yet").fontDesign(.serif) } icon: { Image(systemName: "bubble.left.and.bubble.right") }
        } description: {
            Text("Start one yourself, or turn on a trigger and Redcar starts them for you.")
        } actions: {
            Button("New Agent…") { model.isStartingAgent = true }.primaryButton()
            Button("Go to Triggers") { model.screen = .triggers }
        }
    }
}

struct SelectedAgentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let ref = model.selectedAgent {
            OpenAgentView(ref: ref).id(ref)
        } else {
            ContentUnavailableView("No agent selected", systemImage: "bubble.left.and.bubble.right", description: Text("Choose an agent to see its conversation."))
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
        if let host = model.host(ref.host) {
            AgentDetail(host: host, agentID: ref.agent)
                .onChange(of: host.agent(ref.agent)?.isUnread == true && isInFront, initial: true) { _, isSeen in
                    if isSeen { host.run(.markRead(ref.agent)) }
                }
        } else {
            ContentUnavailableView("This agent is gone", systemImage: "bubble.left.and.bubble.right", description: Text("It was removed, or its Mac isn’t connected."))
        }
    }
}

struct AgentsList: View {
    @Environment(AppModel.self) private var model
    /// Push the conversation instead of selecting it, on iPhone.
    let opensInPlace: Bool
    @State private var search = ""
    @State private var showsEarlier = false
    @Environment(ShellModel.self) private var shell

    var body: some View {
        let groups = AgentGroups(model, search: search)
        Group {
            if groups.isEmpty, search.isEmpty {
                NoAgentsView()
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: search).frame(maxHeight: .infinity)
            } else {
                list(groups)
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
        .searchable(text: $search, placement: .navigationBarDrawer, prompt: "Search agents")
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                Button("Remove Finished Agents…", systemImage: "trash") { shell.removingSeveral = .finished }.disabled(model.hosts.allSatisfy(\.state.agents.isEmpty))
            }
        }
        #endif
    }

    private func list(_ groups: AgentGroups) -> some View {
        #if os(macOS)
        // Not in sections: a row that changes section often stays as high as an empty one.
        List(selection: selection) {
            ForEach(lines(groups)) { line in
                switch line {
                case .title(let title): Text(title).modifier(GroupTitle())
                case .agent(let item): row(item)
                case .earlier(let count): earlierButton(count).modifier(GroupTitle())
                }
            }
            .listRowSeparator(.hidden)
        }
        .onDeleteCommand {
            if !shell.severalAgents.isEmpty { shell.removingSeveral = .chosen(shell.severalAgents) } else { shell.removing = model.selectedAgent }
        }
        // Something was opened from elsewhere.
        .onChange(of: model.selectedAgent) { shell.severalAgents = [] }
        .onChange(of: model.timesOpened) { shell.severalAgents = [] }
        .onDisappear { shell.severalAgents = [] }
        #else
        List(selection: opensInPlace ? nil : Bindable(model).selectedAgent) { sections(groups) }
            .tint(.carRedFill)
        #endif
    }

    #if os(macOS)
    /// The open agent, or several to do something with. The open one stays the same meanwhile.
    private var selection: Binding<Set<AppModel.AgentRef>> {
        Binding { shell.severalAgents.isEmpty ? Set([model.selectedAgent].compactMap(\.self)) : shell.severalAgents } set: { chosen in
            shell.severalAgents = chosen.count > 1 ? chosen : []
            if chosen.count < 2 { model.selectedAgent = chosen.first }
        }
    }

    private enum Line: Identifiable {
        case title(String), agent(AgentGroups.Item), earlier(Int)

        var id: String {
            switch self {
            case .title(let title): title
            case .agent(let item): item.agent.id.uuidString
            case .earlier: "Earlier"
            }
        }
    }

    private func lines(_ groups: AgentGroups) -> [Line] {
        groups.current.flatMap { [.title($0.state.title)] + $0.agents.map(Line.agent) }
            + (groups.earlier.isEmpty ? [] : [.earlier(groups.earlier.count)])
            + (showsEarlier || !search.isEmpty ? groups.earlier.map(Line.agent) : [])
    }

    private struct GroupTitle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 6)
                .selectionDisabled()
                .accessibilityAddTraits(.isHeader)
        }
    }
    #else
    @ViewBuilder private func sections(_ groups: AgentGroups) -> some View {
        ForEach(groups.current, id: \.state) { group in
            Section(group.state.title) {
                ForEach(group.agents, id: \.agent.id, content: row)
            }
            .listSectionSeparator(.hidden)
        }
        if !groups.earlier.isEmpty {
            Section {
                if showsEarlier || !search.isEmpty { ForEach(groups.earlier, id: \.agent.id, content: row) }
            } header: {
                earlierButton(groups.earlier.count)
            }
        }
    }
    #endif

    private func earlierButton(_ count: Int) -> some View {
        Button { withAnimation { showsEarlier.toggle() } } label: {
            HStack(spacing: 4) {
                Text("Earlier (\(count))")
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

    private func row(_ item: AgentGroups.Item) -> some View {
        AgentListRow(item: item, opensInPlace: opensInPlace)
    }
}

private struct AgentListRow: View {
    @Environment(ShellModel.self) private var shell
    @Environment(AppModel.self) private var model
    let item: AgentGroups.Item
    let opensInPlace: Bool

    var body: some View {
        let (host, agent) = item
        let ref = AppModel.AgentRef(host: host.id, agent: agent.id)
        let isSelected = !opensInPlace && model.selectedAgent == ref
        Group {
            if opensInPlace {
                NavigationLink(value: ref) { AgentRow(host: host, agent: agent) }
            } else {
                AgentRow(host: host, agent: agent).padding(.vertical, 4)
            }
        }
        .tag(ref)
        #if os(iOS)
        // The system doesn't always say so.
        .environment(\.backgroundProminence, isSelected ? .increased : .standard)
        #endif
        .contextMenu { if shell.severalAgents.contains(ref) { RemoveSeveralButton() } else { AgentActions(host: host, agent: agent) } }
        .swipeActions(edge: .leading) {
            if agent.isUnread {
                Button("Read", systemImage: "envelope.open") { host.run(.markRead(agent.id)) }.tint(.gray)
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
        // Work that is only here is never put out of sight.
        return hasEnded && !agent.comesBack && !agent.isUnread && !agent.hasUnpushedWork && now.timeIntervalSince(agent.updatedAt) > 24 * 60 * 60
    }

    static func matches(_ agent: Agent, _ search: String) -> Bool {
        let text = [agent.title, agent.activity, AgentWords.reason(agent.reason), agent.place?.name ?? "", agent.branch ?? "", agent.pullRequest.map { "#\($0.number)" } ?? "", agent.state.title, agent.hasUnpushedWork ? UnpushedWords.title : ""].joined(separator: " ")
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains($0) }
    }
}
