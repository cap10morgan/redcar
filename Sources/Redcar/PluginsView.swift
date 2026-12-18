import RedcarCore
import SwiftUI

/// Placeholder until the plugin registry exists.
struct PluginsView: View {
    var body: some View {
        ContentUnavailableView {
            Label("No plugins yet", systemImage: "puzzlepiece.extension")
        } description: {
            Text("Plugins connect triggers, like a Jira ticket moving to In Progress, to Claude Code actions.")
        } actions: {
            Button("Open plugins folder") {
                let folder = RedcarPaths.plugins
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            }
        }
        .navigationTitle("Plugins")
    }
}
