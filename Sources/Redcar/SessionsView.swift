import SwiftUI

/// Placeholder until Claude Code sessions are recorded.
struct SessionsView: View {
    var body: some View {
        ContentUnavailableView(
            "No sessions yet",
            systemImage: "play.circle",
            description: Text("When a trigger fires, the Claude Code session it starts will show up here.")
        )
        .navigationTitle("Sessions")
    }
}
