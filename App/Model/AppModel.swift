import Foundation
import Observation
import RedcarModel

/// Every host this device can see, and where the user is in the app.
@MainActor
@Observable
final class AppModel {
    enum Screen: String, Hashable, CaseIterable, Identifiable {
        case overview, agents, triggers, morning, devices
        var id: Self { self }
    }

    /// An agent on a particular host.
    struct AgentRef: Hashable, Codable {
        var host: UUID
        var agent: Agent.ID
    }

    struct TriggerRef: Hashable {
        var host: UUID
        var trigger: Trigger.ID
    }

    /// This Mac first, then other Macs in the order they were paired.
    private(set) var hosts: [HostModel] = []
    var screen: Screen = .overview
    var selectedAgent: AgentRef?
    /// Counts how often an agent was opened, since that may be the one that is selected already.
    private(set) var timesOpened = 0
    var isStartingAgent = false
    /// A trigger to show in the list, until the list has shown it.
    var shownTrigger: TriggerRef?

    func add(_ host: HostModel) {
        guard !hosts.contains(where: { $0.id == host.id }) else { return }
        if host.isLocal { hosts.insert(host, at: 0) } else { hosts.append(host) }
        host.start()
    }

    func remove(_ id: UUID) {
        hosts.first { $0.id == id }?.stop()
        hosts.removeAll { $0.id == id }
        if selectedAgent?.host == id { selectedAgent = nil }
    }

    func host(_ id: UUID) -> HostModel? { hosts.first { $0.id == id } }
    var localHost: HostModel? { hosts.first(where: \.isLocal) }

    /// Agents across all hosts in one state, most recently changed first.
    func agents(in state: Agent.State) -> [(host: HostModel, agent: Agent)] {
        hosts.flatMap { host in host.agents(in: state).map { (host, $0) } }
            .sorted { $0.agent.updatedAt > $1.agent.updatedAt }
    }

    var waitingCount: Int { hosts.reduce(0) { $0 + $1.agents(in: .waiting).count } }

    func open(_ agent: Agent.ID, on host: UUID) {
        screen = .agents
        selectedAgent = AgentRef(host: host, agent: agent)
        timesOpened += 1
    }

    func open(trigger: Trigger.ID, on host: UUID) {
        screen = .triggers
        shownTrigger = TriggerRef(host: host, trigger: trigger)
    }

    /// Cycles through waiting agents, longest-waiting first.
    func openNextWaiting() {
        let waiting = agents(in: .waiting).reversed().map { AgentRef(host: $0.host.id, agent: $0.agent.id) }
        guard !waiting.isEmpty else { return }
        let next = selectedAgent.flatMap { waiting.firstIndex(of: $0) }.map { waiting[($0 + 1) % waiting.count] } ?? waiting[0]
        open(next.agent, on: next.host)
    }
}
