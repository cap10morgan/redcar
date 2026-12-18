/// A named rule that starts a Claude Code session when something happens.
struct Trigger: Identifiable {
    let name: String
    /// What the session it starts is told to do, in a sentence.
    let action: String

    var id: String { name }
}

/// Triggers grouped by the tool they mainly work with.
struct TriggerCategory: Identifiable {
    let name: String
    let systemImage: String
    let triggers: [Trigger]

    var id: String { name }
}

extension TriggerCategory {
    /// The triggers Redcar ships with. Hard-coded for now so the screen has something to
    /// show; they will come from plugins once those load.
    static let starters: [TriggerCategory] = [
        TriggerCategory(
            name: "Jira",
            systemImage: "ticket",
            triggers: [
                Trigger(
                    name: "Issue is assigned to me and moved to \u{201C}In Progress\u{201D}",
                    action: "Starts a session that tells Claude to implement the ticket."
                ),
            ]
        ),
        TriggerCategory(
            name: "GitHub",
            systemImage: "arrow.triangle.branch",
            triggers: [
                Trigger(
                    name: "Issue is assigned to me and moved to \u{201C}In Progress\u{201D}",
                    action: "Starts a session that tells Claude to implement the issue."
                ),
                Trigger(
                    name: "Review PRs when I am requested",
                    action: "Starts a session that tells Claude to review the pull request."
                ),
            ]
        ),
    ]
}
