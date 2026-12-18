import Foundation

/// Prepares a Claude Code chat that builds a new Redcar trigger.
///
/// Flow: the app installs the `create-redcar-trigger` skill into
/// `<support>/.claude/skills/`, then opens a chat whose working directory is the
/// Redcar support folder, so Claude Code picks the skill up as a project skill and
/// the user can answer its questions. The skill writes the finished plugin into
/// `<support>/plugins/<id>/`, which the plugin registry already watches, so the new
/// plugin loads without restarting Redcar.
public struct TriggerCreator {
    public static let skillName = "create-redcar-trigger"

    public let supportDirectory: URL

    /// - Parameter supportDirectory: `~/Library/Application Support/Redcar`.
    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
    }

    public var skillFile: URL {
        supportDirectory
            .appendingPathComponent(".claude/skills/\(Self.skillName)", isDirectory: true)
            .appendingPathComponent("SKILL.md")
    }

    /// Rewritten on every launch so the session uses the skill that ships with
    /// this build of Redcar.
    public func installSkill(contents: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: skillFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: supportDirectory.appendingPathComponent("plugins", isDirectory: true),
                               withIntermediateDirectories: true)
        try contents.write(to: skillFile, atomically: true, encoding: .utf8)
    }

    /// The chat's first message: `/create-redcar-trigger`, or with `edit <id>` to
    /// change an installed trigger.
    public static func firstMessage(editing pluginID: String? = nil) -> String {
        pluginID.map { "/\(skillName) edit \($0)" } ?? "/\(skillName)"
    }
}
