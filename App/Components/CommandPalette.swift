import RedcarModel
import SwiftUI

/// One thing Cmd-K can find.
struct PaletteItem: Identifiable {
    enum Action {
        case open(AppModel.AgentRef)
        case show(AppModel.Screen)
        case showTrigger(AppModel.TriggerRef)
        case newAgent, addProject, nextWaiting, removeFinished
        case run(HostCommand, on: HostModel)
    }

    var id: String
    var title: String
    var detail: String
    var symbol: String
    var action: Action
    /// Words that find it without being shown.
    var alsoKnownAs = ""

    /// Everything that can be found, in the order an empty search lists it.
    @MainActor
    static func all(in model: AppModel) -> [PaletteItem] {
        var items: [PaletteItem] = []
        let agents = Agent.State.allCases.flatMap { model.agents(in: $0) }
        let agentItems = agents.map { host, agent in
            PaletteItem(id: "agent-\(host.id)-\(agent.id)", title: agent.title, detail: [agent.state.title, AgentRowWords.place(agent, hostLabel: model.hostLabel(host)), agent.hasUnpushedWork ? UnpushedWords.title(agent.unpushed) : nil].compactMap(\.self).joined(separator: " · "), symbol: agent.state.symbol, action: .open(.init(host: host.id, agent: agent.id)), alsoKnownAs: "agent \(agent.branch ?? "") \(AgentWords.reason(agent.reason))")
        }
        items += agentItems.prefix(model.waitingCount)
        items.append(PaletteItem(id: "new", title: "New Agent", detail: "Action", symbol: "plus", action: .newAgent, alsoKnownAs: "start create"))
        if model.waitingCount > 0 {
            items.append(PaletteItem(id: "next", title: "Go to Next Agent Waiting for You", detail: "Action", symbol: "hand.raised", action: .nextWaiting))
        }
        for host in model.hosts where host.connection == .connected {
            let place = model.hostLabel(host).map { "Action on \($0)" } ?? "Action"
            items.append(PaletteItem(id: "summary-\(host.id)", title: "Write Morning Summary Now", detail: place, symbol: "sun.horizon", action: .run(.writeSummaryNow, on: host), alsoKnownAs: "standup"))
            items.append(PaletteItem(id: "services-\(host.id)", title: "Check Services Again", detail: place, symbol: "arrow.clockwise", action: .run(.refreshServices, on: host), alsoKnownAs: "claude github jira refresh"))
        }
        if !agents.isEmpty {
            items.append(PaletteItem(id: "clean", title: "Remove Finished Agents…", detail: "Action", symbol: "trash", action: .removeFinished, alsoKnownAs: "delete old clean up"))
        }
        #if os(macOS)
        if model.localHost != nil {
            items.append(PaletteItem(id: "project", title: "Add Project…", detail: "Action", symbol: "folder.badge.plus", action: .addProject, alsoKnownAs: "folder repository"))
        }
        #endif
        items += AppModel.Screen.allCases.map { PaletteItem(id: "screen-\($0.rawValue)", title: $0.title, detail: "Screen", symbol: $0.symbol, action: .show($0)) }
        items += agentItems.dropFirst(model.waitingCount)
        for host in model.hosts {
            items += host.state.triggers.map { status in
                PaletteItem(id: "trigger-\(host.id)-\(status.id)", title: status.trigger.name, detail: (status.trigger.isOn ? "Trigger, on" : "Trigger, off") + (model.hostLabel(host).map { " · \($0)" } ?? ""), symbol: "bolt", action: .showTrigger(.init(host: host.id, trigger: status.id)), alsoKnownAs: "trigger")
            }
        }
        return items
    }

    /// Items that contain every typed word, the best title matches first.
    static func matching(_ query: String, in items: [PaletteItem]) -> [PaletteItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        let scored: [(item: PaletteItem, score: Int)] = items.compactMap { item in
            var score = 0
            for word in words {
                if item.title.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil {
                    score += 3
                } else if item.title.localizedStandardContains(" " + word) {
                    score += 2
                } else if item.title.localizedStandardContains(word) {
                    score += 1
                } else if !"\(item.detail) \(item.alsoKnownAs)".localizedStandardContains(word) {
                    return nil
                }
            }
            return (item, score)
        }
        return scored.enumerated().sorted { ($0.element.score, $1.offset) > ($1.element.score, $0.offset) }.map(\.element.item)
    }
}

struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Runs after the palette has closed, so an action can open a sheet of its own.
    let onChoose: (PaletteItem.Action) -> Void
    @State private var query = ""
    @State private var selection: PaletteItem.ID?
    @FocusState private var isTyping: Bool

    private var results: [PaletteItem] { PaletteItem.matching(query, in: PaletteItem.all(in: model)) }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Find agents, triggers and actions", text: $query)
                    .textFieldStyle(.plain)
                    .focused($isTyping)
                    .onSubmit(choose)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                #if os(iOS)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                #endif
            }
            .font(.title3)
            .padding(16)
            Divider()
            if results.isEmpty {
                ContentUnavailableView.search(text: query).frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { item in row(item, isSelected: item.id == selected(in: results)) }
                        }
                        .padding(8)
                    }
                    .onChange(of: selection) { _, id in proxy.scrollTo(id) }
                }
            }
        }
        #if os(macOS)
        .frame(width: 560, height: 400)
        .onExitCommand { dismiss() }
        #endif
        .onAppear { isTyping = true }
        .onChange(of: query) { selection = nil }
    }

    private func row(_ item: PaletteItem, isSelected: Bool) -> some View {
        Button { dismiss(); onChoose(item.action) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol).frame(width: 22).foregroundStyle(isSelected ? .white : .secondary)
                Text(item.title).lineLimit(1)
                Spacer(minLength: 12)
                Text(item.detail).font(.callout).foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary).lineLimit(1)
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isSelected ? AnyShapeStyle(Color.carRedFill) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(item.id)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The first result until the arrow keys say otherwise.
    private func selected(in results: [PaletteItem]) -> PaletteItem.ID? {
        results.contains { $0.id == selection } ? selection : results.first?.id
    }

    /// Looks anew at what there is. The field keeps what it was given when it was last typed in, and agents may have
    /// come or gone since.
    private func move(_ step: Int) -> KeyPress.Result {
        let results = results
        guard let index = results.firstIndex(where: { $0.id == selected(in: results) }) else { return .ignored }
        selection = results[min(max(index + step, 0), results.count - 1)].id
        return .handled
    }

    /// Looks anew too, for the same reason.
    private func choose() {
        let results = results
        guard let item = results.first(where: { $0.id == selected(in: results) }) else { return }
        dismiss()
        onChoose(item.action)
    }
}
