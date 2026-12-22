import RedcarModel
import SwiftUI

/// The menus, on the Mac and in the iPad's menu bar. Every shortcut is here so it can be found.
struct RedcarCommands: Commands {
    let model: AppModel
    let shell: ShellModel
    #if os(macOS)
    @AppStorage(MenuBarItem.isShownKey) private var showsMenuBarItem = true
    #endif

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Agent…", systemImage: "plus") { show { model.isStartingAgent = true } }
                .keyboardShortcut("n")
                .disabled(model.hosts.isEmpty)
            #if os(macOS)
            Button("Add Project…", systemImage: "folder.badge.plus") { show { shell.isAddingProject = true } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(model.localHost == nil)
            #endif
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(AppModel.Screen.allCases.enumerated()), id: \.element) { index, screen in
                Button(screen.title, systemImage: screen.symbol) { show { model.screen = screen } }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
            Button("Find Agents and Actions…", systemImage: "magnifyingglass") { show { shell.isFinding = true } }
                .keyboardShortcut("k")
            #if os(macOS)
            Toggle("Show in Menu Bar", isOn: $showsMenuBarItem)
            #endif
            Divider()
        }
        CommandMenu("Agent") {
            Button("Next Waiting for You", systemImage: "hand.raised") { show { model.openNextWaiting() } }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(model.waitingCount == 0)
            Divider()
            if model.screen == .agents, let (host, agent) = model.openAgent {
                AgentActions(host: host, agent: agent).environment(shell)
            } else {
                Button("Stop", systemImage: "stop.circle") {}.disabled(true)
                Button("Resume", systemImage: "play.circle") {}.disabled(true)
                Divider()
                Button("Remove…", systemImage: "trash") {}.disabled(true)
            }
        }
    }

    /// Menus work with the window closed, so bring it back first.
    private func show(_ action: () -> Void) {
        shell.showWindow()
        action()
    }
}
