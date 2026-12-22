import RedcarModel
import SwiftUI

/// The one set of words for an agent's settings, wherever they are shown.
enum AgentWords {
    static let models = ["fable", "opus", "sonnet", "haiku"]

    static func model(_ model: String?) -> String {
        guard let model else { return "Default model" }
        return models.contains(model) ? model.capitalized : model
    }

    static func effort(_ effort: Effort?) -> String {
        switch effort {
        case nil: "Default effort"
        case .low: "Low effort"
        case .medium: "Medium effort"
        case .high: "High effort"
        case .xhigh: "Extra high effort"
        case .max: "Maximum effort"
        }
    }

    static func permission(_ mode: PermissionMode) -> String {
        switch mode {
        case .manual: "Ask first"
        case .acceptEdits: "Accept edits"
        case .auto: "Auto"
        case .plan: "Plan only"
        }
    }

    static func permissionDetail(_ mode: PermissionMode) -> String {
        switch mode {
        case .manual: "Asks before edits and commands"
        case .acceptEdits: "Edits files, asks before other things"
        case .auto: "Claude Code decides what is safe"
        case .plan: "Reads and plans, changes nothing"
        }
    }

    static func reason(_ reason: Agent.Reason) -> String {
        switch reason {
        case .person(nil): "Started by you"
        case .person(let device?): "Started from \(device)"
        case .trigger(_, _, let event, _): event
        }
    }
}

extension HostModel {
    func model(of agent: Agent) -> Binding<String?> { Binding { agent.model } set: { self.run(.setModel(agent.id, $0)) } }
    func effort(of agent: Agent) -> Binding<Effort?> { Binding { agent.effort } set: { self.run(.setEffort(agent.id, $0)) } }
    func permissionMode(of agent: Agent) -> Binding<PermissionMode> { Binding { agent.permissionMode } set: { self.run(.setPermissionMode(agent.id, $0)) } }
}

/// Model, effort and permissions side by side.
struct AgentSettingMenus: View {
    let host: HostModel
    let agent: Agent

    var body: some View {
        SettingMenu(title: AgentWords.model(agent.model)) { ModelPicker(host: host, agent: agent).pickerStyle(.inline) }
            .help("Model")
            .fixedSize()
        SettingMenu(title: AgentWords.effort(agent.effort)) { EffortField(effort: host.effort(of: agent)).pickerStyle(.inline) }
            .help("How long Claude thinks")
            .fixedSize()
        SettingMenu(title: AgentWords.permission(agent.permissionMode)) { PermissionPicker(host: host, agent: agent).pickerStyle(.inline) }
            .help(AgentWords.permissionDetail(agent.permissionMode))
            .fixedSize()
    }
}

/// The same three in one menu, for narrow places.
struct AgentSettingsMenu: View {
    let host: HostModel
    let agent: Agent

    var body: some View {
        Menu {
            ModelPicker(host: host, agent: agent).pickerStyle(.menu)
            EffortField(effort: host.effort(of: agent)).pickerStyle(.menu)
            PermissionPicker(host: host, agent: agent).pickerStyle(.menu)
        } label: {
            MenuLabel(title: AgentWords.permission(agent.permissionMode))
        }
        .accessibilityLabel("Model, effort and permissions")
    }
}

private struct SettingMenu<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: { MenuLabel(title: title) }
    }
}

/// A menu's current choice, quietly marked as one.
struct MenuLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 3) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.caption2).imageScale(.small)
        }
        .contentShape(.rect)
        .fingerSized()
    }
}

/// `ModelField` for a menu, which can't ask for another name.
private struct ModelPicker: View {
    let host: HostModel
    let agent: Agent

    var body: some View {
        Picker("Model", selection: host.model(of: agent)) {
            Text(AgentWords.model(nil)).tag(String?.none)
            ForEach(AgentWords.models + [agent.model].compactMap(\.self).filter { !AgentWords.models.contains($0) }, id: \.self) {
                Text(AgentWords.model($0)).tag(String?.some($0))
            }
        }
    }
}

/// `PermissionModeField` for a menu, which has no room to explain.
private struct PermissionPicker: View {
    let host: HostModel
    let agent: Agent

    var body: some View {
        Picker("Permissions", selection: host.permissionMode(of: agent)) {
            ForEach(PermissionMode.allCases, id: \.self) { Text(AgentWords.permission($0)).tag($0) }
        }
    }
}
