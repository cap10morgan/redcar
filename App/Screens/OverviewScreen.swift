import RedcarModel
import SwiftUI

/// What is Redcar watching, what is it doing, and what needs me?
struct OverviewScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let waiting = model.agents(in: .waiting)
        let working = model.agents(in: .working) + model.agents(in: .queued)
        let loaded = model.hosts.filter(\.hasSaidSomething)
        let starting = loaded.filter(\.needsGettingStarted)

        Form {
            if !loaded.isEmpty, starting.count == loaded.count {
                ForEach(starting) { GettingStarted(host: $0) }
            } else {
                NeedsYou(headline: OverviewWords.headline(loaded.map(\.state)), waiting: waiting)
                WorkingNow(working: working)
                let ended = model.agents(in: .failed) + model.agents(in: .finished) + model.agents(in: .stopped)
                let new = ended.filter { $0.agent.isUnread && $0.agent.state != .stopped }
                AgentSection(title: "New results", agents: new)
                // Agents above say it in their own rows.
                AgentSection(title: "Not pushed", agents: ended.filter { ended in ended.agent.hasUnpushedWork && !new.contains { $0.agent.id == ended.agent.id } })
            }
            ServicesToSetUp(hosts: loaded.filter { !$0.needsGettingStarted })
            Watching(hosts: loaded)
            Recent(hosts: loaded)
        }
        .formStyle(.grouped)
        .readableWidth()
    }
}

// MARK: - Needs you

private struct NeedsYou: View {
    /// The sentence that sums up the whole screen. It lives in this section's header
    /// because it is the first thing on the page and isn't a row.
    let headline: String
    let waiting: [(host: HostModel, agent: Agent)]

    var body: some View {
        if waiting.isEmpty {
            Section {
                IconRow { Text("Nothing is waiting for you") } icon: { Image(systemName: "checkmark").foregroundStyle(Color.signalGreen) }
                    .foregroundStyle(.secondary)
            } header: {
                header
            }
        } else {
            ForEach(waiting, id: \.agent.id) { host, agent in
                Section {
                    AgentLink(host: host, agent: agent, showsActivity: false)
                    RequestCard(host: host, agent: agent)
                } header: {
                    if agent.id == waiting.first?.agent.id { header }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(headline)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Needs you").accessibilityAddTraits(.isHeader)
        }
        .textCase(nil)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Working now

private struct WorkingNow: View {
    let working: [(host: HostModel, agent: Agent)]

    var body: some View {
        if !working.isEmpty {
            Section("Working now") {
                ForEach(working, id: \.agent.id) { host, agent in AgentLink(host: host, agent: agent) }
            }
        }
    }
}

/// Agents that are over but not done with: those nobody has looked at yet, and those with work that is on no remote.
private struct AgentSection: View {
    let title: LocalizedStringKey
    let agents: [(host: HostModel, agent: Agent)]
    @State private var showsAll = false
    private static let limit = 6

    var body: some View {
        if !agents.isEmpty {
            Section(title) {
                ForEach(showsAll ? agents[...] : agents.prefix(Self.limit), id: \.agent.id) { host, agent in AgentLink(host: host, agent: agent) }
                if agents.count > Self.limit {
                    Button(showsAll ? "Show Fewer" : "Show All \(agents.count)") { withAnimation { showsAll.toggle() } }
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}

/// An agent's row that opens its conversation.
private struct AgentLink: View {
    @Environment(AppModel.self) private var model
    let host: HostModel
    let agent: Agent
    var showsActivity = true

    var body: some View {
        Button { model.open(agent.id, on: host.id) } label: {
            AgentRow(host: host, agent: agent, showsActivity: showsActivity).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the conversation")
        .contextMenu { AgentActions(host: host, agent: agent) }
    }
}

// MARK: - Setup

private struct ServicesToSetUp: View {
    let hosts: [HostModel]
    /// Services the user said they don't use.
    @AppStorage("ignoredServices") private var ignored = ""

    var body: some View {
        let rows = hosts.flatMap { host in host.state.services.map { Row(host: host, status: $0) } }.filter { row in
            OverviewWords.problem(row.status) != nil && (row.isNeeded || !isIgnored(row.status.service))
        }
        if !rows.isEmpty {
            Section("Needs setup") {
                ForEach(rows) { row in
                    ServiceRow(host: row.host, status: row.status, onIgnore: row.isNeeded ? nil : { ignore(row.status.service) })
                }
            }
        }
    }

    private struct Row: Identifiable {
        let host: HostModel
        let status: ServiceStatus
        var id: String { "\(host.id) \(status.service)" }
        @MainActor var isNeeded: Bool { host.needs(status.service) }
    }

    private func isIgnored(_ service: ServiceStatus.Service) -> Bool { ignored.split(separator: ",").contains(Substring(service.rawValue)) }
    private func ignore(_ service: ServiceStatus.Service) { ignored += (ignored.isEmpty ? "" : ",") + service.rawValue }
}

private struct ServiceRow: View {
    @Environment(AppModel.self) private var model
    let host: HostModel
    let status: ServiceStatus
    var onIgnore: (() -> Void)?

    var body: some View {
        if let problem = OverviewWords.problem(status) {
            LabeledContent {
                HStack {
                    if let onIgnore { Button("I Don’t Use This", action: onIgnore) }
                    #if os(macOS)
                    if status.service == .jira, host.isLocal {
                        SettingsButton("Sign In…", tab: .jira)
                    } else {
                        checkAgain
                    }
                    #else
                    checkAgain
                    #endif
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } label: {
                IconRow {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(problem.title)
                        Text(problem.detail + (host.isLocal ? "" : " Do this on \(host.state.host.name)."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var checkAgain: some View { Button("Check Again") { host.run(.refreshServices) } }
}

// MARK: - Watching

private struct Watching: View {
    @Environment(AppModel.self) private var model
    let hosts: [HostModel]
    @State private var showsAll = false
    private static let limit = 6

    var body: some View {
        let on = hosts.flatMap { host in host.state.triggers.filter(\.trigger.isOn).map { (host: host, status: $0) } }
            .sorted { Self.rank($0.status) < Self.rank($1.status) }
        let off = hosts.reduce(0) { $0 + $1.state.triggers.count { !$0.trigger.isOn } }
        if !on.isEmpty || off > 0 {
            Section {
                if on.isEmpty { Text("No triggers are on.").foregroundStyle(.secondary) }
                ForEach(showsAll ? on[...] : on.prefix(Self.limit), id: \.status.id) { host, status in
                    TriggerSentenceRow(host: host, status: status)
                }
                if on.count > Self.limit {
                    Button(showsAll ? "Show Fewer" : "Show All \(on.count)") { withAnimation { showsAll.toggle() } }
                        .buttonStyle(.borderless)
                }
            } header: {
                Text("Watching")
            } footer: {
                if off > 0 {
                    Button(off == 1 ? "1 more trigger is off" : "\(off) more triggers are off") { model.screen = .triggers }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Broken ones first, standing answers last.
    private static func rank(_ status: TriggerStatus) -> Int {
        if status.problem != nil { return 0 }
        if case .agent = status.trigger.when { return 2 }
        return 1
    }
}

private struct TriggerSentenceRow: View {
    @Environment(AppModel.self) private var model
    let host: HostModel
    let status: TriggerStatus

    var body: some View {
        Button { model.open(trigger: status.id, on: host.id) } label: {
            IconRow {
                VStack(alignment: .leading, spacing: 3) {
                    Text(status.trigger.sentence(among: host.state.triggers))
                        .lineLimit(3)
                    if let problem = status.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(WatchingWords.status(status, now: context.date) + (model.hostLabel(host).map { " · \($0)" } ?? ""))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(status.trigger.name)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Check Now", systemImage: "arrow.clockwise") { host.run(.checkTriggerNow(status.id)) }
            Button("Turn Off", systemImage: "bolt.slash") {
                var trigger = status.trigger
                trigger.isOn = false
                host.run(.saveTrigger(trigger))
            }
        }
    }

    private var symbol: String {
        switch status.trigger.when {
        case .jira: "checklist"
        case .github: "arrow.triangle.pull"
        case .agent: "bubble.left.and.text.bubble.right"
        case .schedule: "calendar"
        case .command: "terminal"
        }
    }
}

// MARK: - Recent

private struct Recent: View {
    let hosts: [HostModel]
    @State private var limit = 6

    var body: some View {
        let all = hosts.flatMap { host in host.state.recent.map { (host: host, activity: $0) } }.sorted { $0.activity.date > $1.activity.date }
        if !all.isEmpty {
            Section("Recent") {
                ForEach(all.prefix(limit), id: \.activity.id) { host, activity in ActivityRow(host: host, activity: activity) }
                if all.count > limit {
                    Button("Show More") { withAnimation { limit += 20 } }
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}

private struct ActivityRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let host: HostModel
    let activity: Activity

    var body: some View {
        switch OverviewWords.destination(activity, in: host.state) {
        case .agent(let id): button("Opens the conversation") { model.open(id, on: host.id) }
        case .page(let url): button("Opens in your browser") { openURL(url) }
        case .morning: button("Opens the morning summary") { model.screen = .morning }
        case .trigger(let id): button("Opens the trigger") { model.open(trigger: id, on: host.id) }
        case nil: row
        }
    }

    private func button(_ hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { row }
            .buttonStyle(.plain)
            .accessibilityHint(hint)
    }

    private var row: some View {
        IconRow {
            HStack(alignment: .firstTextBaseline) {
                Text(activity.text).lineLimit(2)
                Spacer(minLength: 12)
                AgeText(date: activity.date).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: OverviewWords.symbol(activity.kind))
                .foregroundStyle(.secondary)
                .accessibilityLabel(OverviewWords.name(activity.kind))
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: -

extension HostModel {
    /// Whether something that is switched on can't work without this service.
    fileprivate func needs(_ service: ServiceStatus.Service) -> Bool {
        service == .claude || state.triggers.contains { status in
            guard status.trigger.isOn else { return false }
            return switch status.trigger.when {
            case .jira: service == .jira
            case .github: service == .github
            default: false
            }
        }
    }
}

extension View {
    /// Keeps a form's rows to a comfortable line length in a wide window, with the scroll bar at the edge.
    fileprivate func readableWidth(_ width: CGFloat = 760) -> some View { modifier(ReadableWidth(width: width)) }
}

private struct ReadableWidth: ViewModifier {
    let width: CGFloat
    @State private var available: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, available > width ? (available - width) / 2 : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { available = $0 }
    }
}
