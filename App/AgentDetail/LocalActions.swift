#if os(macOS)
import AppKit
import RedcarModel

/// Things to do with an agent's folder when the agent runs on this Mac.
@MainActor
enum LocalActions {
    struct FolderApp: Identifiable {
        var id: String
        var name: String
        var url: URL
    }

    /// Installed ones only, in a fixed order.
    static let editors = installed([
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.apple.dt.Xcode",
        "com.sublimetext.4", "com.panic.Nova", "com.jetbrains.intellij", "com.jetbrains.WebStorm",
    ])
    static let terminals = installed([
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
    ])

    private static func installed(_ ids: [String]) -> [FolderApp] {
        ids.compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
                FolderApp(id: id, name: $0.deletingPathExtension().lastPathComponent, url: $0)
            }
        }
    }

    static func open(_ folder: String, with app: FolderApp) async throws {
        try check(folder)
        _ = try await NSWorkspace.shared.open([URL(filePath: folder, directoryHint: .isDirectory)], withApplicationAt: app.url, configuration: .init())
    }

    static func reveal(_ path: String) throws {
        try check(path)
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    /// Opens `claude --resume` in Terminal. A script file needs no permission to control Terminal.
    static func continueInClaudeCode(_ agent: Agent, claude: String) async throws {
        guard let session = agent.claudeSession else { throw HostError("This conversation can’t be continued yet.") }
        try check(agent.workingPath)
        guard let terminal = terminals.first(where: { $0.id == "com.apple.Terminal" }) else { throw HostError("Terminal isn’t on this Mac.") }
        let command = claude.isEmpty ? "claude" : quoted((claude as NSString).expandingTildeInPath)
        // The login shell sets the PATH that finds `claude`.
        let script = """
        #!/bin/sh
        rm -f "$0"
        cd \(quoted(agent.workingPath)) || exit 1
        exec "${SHELL:-/bin/zsh}" -l -i -c \(quoted("\(command) --resume \(quoted(session))"))
        """
        let file = FileManager.default.temporaryDirectory.appending(path: "Continue \(agent.id).command")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: terminal.url, configuration: .init())
    }

    static func quoted(_ text: String) -> String { "'" + text.replacing("'", with: "'\\''") + "'" }

    private static func check(_ path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { throw HostError("“\((path as NSString).lastPathComponent)” isn’t there any more.") }
    }
}
#endif
