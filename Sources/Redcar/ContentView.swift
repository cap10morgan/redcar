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
    @State private var selection: SidebarItem? = .triggers
    @State private var showingCreatePlugin = false

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.title, systemImage: item.systemImage)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            switch selection {
            case .triggers, nil:
                TriggersView()
            case .sessions:
                SessionsView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingCreatePlugin = true
                } label: {
                    Label("Create new plugin", systemImage: "plus")
                }
                .help("Create new plugin")
            }
        }
        // Placeholder: this will hand off to a Claude Code skill that builds the plugin.
        .alert("Create new plugin", isPresented: $showingCreatePlugin) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Not built yet. This will start Claude Code with a skill that builds your plugin and loads it without a restart.")
        }
    }
}
