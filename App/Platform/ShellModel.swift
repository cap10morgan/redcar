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
    /// What was typed into New Agent, so closing the sheet by accident loses nothing.
    var newAgentPrompt = ""
    /// Brings the main window back after it was closed. Set by the window when it first appears.
    @ObservationIgnored var showWindow: () -> Void = {}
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
