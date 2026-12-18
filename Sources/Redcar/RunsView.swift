import SwiftUI

/// Placeholder until Claude Code runs are recorded.
struct RunsView: View {
    var body: some View {
        ContentUnavailableView(
            "No runs yet",
            systemImage: "play.circle",
            description: Text("When a trigger fires, the Claude Code run it starts will show up here.")
        )
        .navigationTitle("Runs")
    }
}
