import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case plugins
    case runs

    var id: Self { self }

    var title: String {
        switch self {
        case .plugins: "Plugins"
        case .runs: "Runs"
        }
    }

    var systemImage: String {
        switch self {
        case .plugins: "puzzlepiece.extension"
        case .runs: "play.circle"
        }
    }
}

struct ContentView: View {
    @State private var selection: SidebarItem? = .plugins
    @State private var showingCreatePlugin = false

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.title, systemImage: item.systemImage)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            switch selection {
            case .plugins, nil:
                PluginsView()
            case .runs:
                RunsView()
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
