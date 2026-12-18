import AppKit
import RedcarCore

/// Opens Claude Code in Terminal with the create-redcar-trigger skill: to build a
/// new trigger (the + button) or to change an installed one (clicking a trigger).
/// The result lands in the watched plugins folder, so it loads without a restart.
@MainActor
enum TriggerBuilder {
    static func launch(engine: RedcarEngine, editing pluginID: String? = nil) throws {
        let path = engine.runner.claudePath
        let creator = TriggerCreator(supportDirectory: engine.paths.root,
                                     claudeExecutable: path.isEmpty ? "claude" : path)
        try creator.installSkill(contents: try bundledSkill())
        let script = try creator.writeLaunchScript(editing: pluginID)
        guard NSWorkspace.shared.open(script) else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Terminal didn't open \(script.path).",
            ])
        }
    }

    private static func bundledSkill() throws -> String {
        guard let url = Bundle.module.url(forResource: "SKILL", withExtension: "md",
                                          subdirectory: "skills/\(TriggerCreator.skillName)") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
