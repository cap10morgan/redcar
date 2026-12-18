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
    @State private var showingCreateTrigger = false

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
                    showingCreateTrigger = true
                } label: {
                    Label("Create new trigger", systemImage: "plus")
                }
                .help("Create new trigger")
            }
        }
        // Placeholder: this will start a Claude Code session with the create-redcar-trigger skill.
        .alert("Create new trigger", isPresented: $showingCreateTrigger) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Not built yet. This will start a Claude session that asks what event to watch for and what Redcar should do in response.")
        }
    }
}
