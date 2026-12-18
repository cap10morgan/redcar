import Foundation
import RedcarCore

/// Opens a Claude Code chat with the create-redcar-trigger skill: to build a new
/// trigger (the + button) or to change an installed one (clicking a trigger).
/// The result lands in the watched plugins folder, so it loads without a restart.
@MainActor
enum TriggerBuilder {
    static func start(engine: RedcarEngine, editing pluginID: String? = nil) throws -> ChatSession {
        let creator = TriggerCreator(supportDirectory: engine.paths.root)
        try creator.installSkill(contents: try bundledSkill())
        return try engine.startChat(
            title: pluginID.map { "Modify \($0)" } ?? "New trigger",
            in: engine.paths.root,
            firstMessage: TriggerCreator.firstMessage(editing: pluginID)
        )
    }

    private static func bundledSkill() throws -> String {
        guard let url = Bundle.module.url(forResource: "SKILL", withExtension: "md",
                                          subdirectory: "skills/\(TriggerCreator.skillName)") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
