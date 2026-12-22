import RedcarModel
import SwiftUI

/// The menus, on the Mac and in the iPad's menu bar. Every shortcut that works in a whole window is here, so it can be found.
/// A menu is only brought up to date when it opens, so an item with a shortcut is never disabled:
/// it could still look unavailable, and swallow the shortcut, long after that stopped being true.
struct RedcarCommands: Commands {
    let model: AppModel
    let shell: ShellModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) { FileItems(model: model, shell: shell) }
        CommandGroup(after: .textEditing) { FindItems(shell: shell) }
        CommandGroup(before: .sidebar) { ViewItems(model: model, shell: shell) }
        CommandMenu("Agent") { AgentItems(model: model, shell: shell) }
        CommandGroup(replacing: .help) {
            if let help = URL(string: "https://github.com/cap10morgan/redcar#readme") { Link("Redcar Help", destination: help) }
        }
    }
}

extension ShellModel {
    /// Menus work with the window closed, so bring it back first.
    fileprivate func show(_ action: () -> Void) {
        showWindow()
        action()
    }
}

private struct FileItems: View {
    let model: AppModel
    let shell: ShellModel

    var body: some View {
        Button("New Agent…", systemImage: "plus") {
            shell.show { if model.hosts.isEmpty { model.screen = .devices } else { model.isStartingAgent = true } }
        }
        .keyboardShortcut("n")
        #if os(macOS)
        Button("Add Project…", systemImage: "folder.badge.plus") { shell.show { shell.isAddingProject = true } }
            .keyboardShortcut("o", modifiers: [.command, .shift])
        #endif
    }
}

/// These do nothing while no agent is open.
private struct FindItems: View {
    let shell: ShellModel

    var body: some View {
        Button("Find in Conversation", systemImage: "magnifyingglass") { shell.page?.find() }.keyboardShortcut("f")
        Button("Find Next") { shell.page?.step(1) }.keyboardShortcut("g")
        Button("Find Previous") { shell.page?.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift])
    }
}

private struct ViewItems: View {
    let model: AppModel
    let shell: ShellModel
    #if os(macOS)
    @AppStorage(MenuBarItem.isShownKey, store: .redcar) private var showsMenuBarItem = true
    #endif

    var body: some View {
        ForEach(Array(AppModel.Screen.allCases.enumerated()), id: \.element) { index, screen in
            Button(screen.title, systemImage: screen.symbol) { shell.show { model.screen = screen } }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
        }
        Divider()
        Button("Find Agents, Triggers and Actions…", systemImage: "magnifyingglass") { shell.show { shell.isFinding = true } }
            .keyboardShortcut("k")
        #if os(macOS)
        Toggle("Show in Menu Bar", isOn: $showsMenuBarItem)
        #endif
        Divider()
    }
}

private struct AgentItems: View {
    let model: AppModel
    let shell: ShellModel

    var body: some View {
        Button("Next Waiting for You", systemImage: "hand.raised") { shell.show { model.openNextWaiting() } }
            .keyboardShortcut("j", modifiers: [.command, .shift])
        Button("Show or Hide Info", systemImage: "info.circle") { shell.page?.toggleInfo() }
            .keyboardShortcut("i", modifiers: [.command, .option])
        Divider()
        if model.screen == .agents, !shell.severalAgents.isEmpty {
            RemoveSeveralButton().environment(shell)
        } else if model.screen == .agents, let (host, agent) = model.openAgent {
            AgentActions(host: host, agent: agent).environment(shell)
        } else {
            Button("Stop", systemImage: "stop.circle") {}.disabled(true)
            Button("Resume", systemImage: "play.circle") {}.disabled(true)
            Divider()
            Button("Remove…", systemImage: "trash") {}.disabled(true)
        }
        Button("Remove Finished Agents…") { shell.show { shell.removingSeveral = .finished } }
    }
}
