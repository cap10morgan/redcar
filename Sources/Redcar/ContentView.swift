import RedcarCore
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case triggers
    case sessions

    var id: Self { self }

    var title: String {
        switch self {
        case .triggers: "Triggers"
        case .sessions: "Sessions"
        }
    }

    var systemImage: String {
        switch self {
        case .triggers: "bolt"
        case .sessions: "play.circle"
        }
    }
}

struct ContentView: View {
    @Environment(RedcarEngine.self) private var engine
    @Environment(\.openWindow) private var openWindow
    @AppStorage("claudeExecutablePath") private var claudeExecutablePath = ""
    @State private var selection: SidebarItem? = .triggers
    @State private var createTriggerError: String?

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.title, systemImage: item.systemImage)
                    .badge(item == .sessions ? waitingSessions : 0)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            switch selection {
            case .triggers, nil:
                TriggersView(modify: { openChat(try TriggerBuilder.start(engine: engine, editing: $0.folderName)) })
            case .sessions:
                SessionsView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: createTrigger) {
                    Label("Create new trigger", systemImage: "plus")
                }
                .help("Create new trigger")
            }
        }
        .onChange(of: claudeExecutablePath, initial: true) {
            engine.runner.claudePath = claudeExecutablePath
        }
        .alert("Couldn't start Claude Code", isPresented: Binding(
            get: { createTriggerError != nil },
            set: { if !$0 { createTriggerError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(createTriggerError ?? "")
        }
    }

    private func createTrigger() {
        do {
            openChat(try TriggerBuilder.start(engine: engine))
        } catch {
            createTriggerError = error.localizedDescription
        }
    }

    private func openChat(_ chat: ChatSession) {
        openWindow(id: ChatWindow.id, value: chat.id)
    }

    private var waitingSessions: Int {
        engine.runner.runs.filter { $0.status == .awaitingApproval }.count
    }
}
