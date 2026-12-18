import RedcarCore
import SwiftUI

/// Placeholder until the plugin registry exists.
struct TriggersView: View {
    var body: some View {
        ContentUnavailableView {
            Label("No triggers yet", systemImage: "bolt")
        } description: {
            Text("Triggers come from plugins and start Claude Code when something happens, like a Jira ticket moving to In Progress.")
        } actions: {
            Button("Open plugins folder") {
                let folder = RedcarPaths.plugins
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            }
        }
        .navigationTitle("Triggers")
    }
}
