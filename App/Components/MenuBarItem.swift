#if os(macOS)
import RedcarModel
import SwiftUI

/// The waiting count, and answers without opening the window.
struct MenuBarItem: Scene {
    static let isShownKey = "showsMenuBarItem"
    let model: AppModel
    let shell: ShellModel
    @AppStorage(isShownKey, store: .redcar) private var isShown = true

    var body: some Scene {
        MenuBarExtra(isInserted: $isShown) {
            MenuBarContent()
                .environment(model)
                .environment(shell)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "tram.fill")
                if model.waitingCount > 0 { Text("\(model.waitingCount)") }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.waitingCount > 0 ? "Redcar, \(model.waitingCount) waiting for you" : "Redcar")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let waiting = model.agents(in: .waiting)
        let working = model.agents(in: .working)
        VStack(alignment: .leading, spacing: 0) {
            Text(OverviewWords.headline(model.hosts.map(\.state)))
                .font(.headline)
                .padding(16)
            if !waiting.isEmpty || !working.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(waiting, id: \.agent.id) { host, agent in
                            VStack(alignment: .leading, spacing: 8) {
                                open(host, agent, showsActivity: false)
                                RequestCard(host: host, agent: agent)
                            }
                        }
                        ForEach(working, id: \.agent.id) { host, agent in open(host, agent) }
                    }
                    .padding(16)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 480)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Open Redcar") { showWindow() }
                Button("New Agent…") { showWindow(); model.isStartingAgent = true }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.accessoryBar)
            .padding(10)
        }
        .frame(width: 380)
        .environment(\.isInMenuBar, true)
    }

    private func open(_ host: HostModel, _ agent: Agent, showsActivity: Bool = true) -> some View {
        Button { model.open(agent.id, on: host.id); showWindow() } label: {
            AgentRow(host: host, agent: agent, showsActivity: showsActivity).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func showWindow() {
        dismiss()
        openWindow(id: ShellModel.windowID)
        NSApp.activate()
    }
}
#endif
