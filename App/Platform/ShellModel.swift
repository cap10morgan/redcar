import Foundation
import Observation
import RedcarModel

/// What the window itself is showing on top of the current screen.
@MainActor
@Observable
final class ShellModel {
    static let windowID = "main"

    var isFinding = false
    var isAddingProject = false
    /// The agent someone asked to remove, until they confirm.
    var removing: AppModel.AgentRef?
    /// The same for several at once.
    var removingSeveral: Removal?
    /// More than one agent chosen in the list, on a Mac. Empty while there is just the open one.
    var severalAgents: Set<AppModel.AgentRef> = []
    /// What was put into New Agent, so closing the sheet by accident loses nothing.
    var newAgentPrompt = ""
    var newAgentImages: [AgentDraft.Image] = []
    /// What was put into New Agent and sent, while nobody knows whether an agent came of it.
    private(set) var unconfirmedStarts: [Unconfirmed] = []
    /// The trigger being reviewed or changed. It belongs to the window, so it stays open when the screen behind it changes.
    var editing: TriggerEditing?
    @ObservationIgnored private var descriptions: [HostModel.ID: TriggerDescription] = [:]
    /// The agent's page that is open, for the menus.
    @ObservationIgnored var page: PageActions?
    /// Brings the main window back after it was closed. Set by the window when it first appears.
    @ObservationIgnored var showWindow: () -> Void = {}

    /// Starts an agent with what is in New Agent. Nil if nobody can tell whether it did, which New Agent then says.
    func startAgent(_ plan: AgentPlan, on host: HostModel) async throws -> Agent.ID? {
        let start = Unconfirmed(draft: AgentDraft(text: newAgentPrompt, images: newAgentImages))
        func empty() { (newAgentPrompt, newAgentImages) = ("", []) }
        do {
            let result = try await host.perform(.startAgent(title: nil, plan, images: newAgentImages.map(\.data))) {
                unconfirmedStarts.append(start)
                empty()
            }
            if unconfirmedStarts.contains(where: { $0.id == start.id }) { discard(start.id) } else { empty() }
            if case .agent(let id) = result { return id }
        } catch is UnconfirmedError {
            // An agent begins with its prompt. One that waits in the queue has no conversation yet.
            for agent in host.state.agents where agent.createdAt > start.sent.addingTimeInterval(-300) {
                guard case .person = agent.reason else { continue }
                if await host.recount(of: { $0 == plan.prompt }, saidTo: agent.id, since: start.sent) ?? 0 > 0 {
                    discard(start.id)
                    return agent.id
                }
            }
            if let i = unconfirmedStarts.firstIndex(where: { $0.id == start.id }) { unconfirmedStarts[i].needsDecision = true }
        } catch {
            if unconfirmedStarts.contains(where: { $0.id == start.id }) { putBack(start) }
            throw error
        }
        return nil
    }

    /// Returns it to New Agent, before anything written there since.
    func putBack(_ start: Unconfirmed) {
        discard(start.id)
        newAgentPrompt = [start.draft.text, newAgentPrompt].filter { !$0.isEmpty }.joined(separator: "\n")
        newAgentImages = start.draft.images + newAgentImages
    }

    func discard(_ start: Unconfirmed.ID) { unconfirmedStarts.removeAll { $0.id == start } }

    /// The trigger being described for one Mac, kept while other screens are open.
    func description(for host: HostModel) -> TriggerDescription {
        if let known = descriptions[host.id] { return known }
        let new = TriggerDescription()
        descriptions[host.id] = new
        return new
    }
}

/// What the menus can do with an agent's page.
struct PageActions {
    /// The page's own. The same agent can have a new page before its old one is gone.
    let id: UUID
    let find: () -> Void
    /// To the next match, or with -1 the one before.
    let step: (Int) -> Void
    let toggleInfo: () -> Void
}

extension AppModel.Screen {
    var title: String {
        switch self {
        case .overview: "Overview"
        case .agents: "Agents"
        case .triggers: "Triggers"
        case .morning: "Morning"
        case .devices: "Devices"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "house"
        case .agents: "bubble.left.and.bubble.right"
        case .triggers: "bolt"
        case .morning: "sun.horizon"
        case .devices: "macbook.and.iphone"
        }
    }
}

extension AppModel {
    /// The selected agent, if its host still has it.
    var openAgent: (host: HostModel, agent: Agent)? { selectedAgent.flatMap(resolve) }

    func resolve(_ ref: AgentRef) -> (host: HostModel, agent: Agent)? {
        guard let host = host(ref.host), let agent = host.agent(ref.agent) else { return nil }
        return (host, agent)
    }

    /// Says which Mac something is on, only when that could be unclear.
    func hostLabel(_ host: HostModel) -> String? { hosts.count > 1 ? host.state.host.name : nil }
}
