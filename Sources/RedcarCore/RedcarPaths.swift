import Foundation

/// Where Redcar keeps things on disk.
///
///     ~/Library/Application Support/Redcar/
///       plugins/<plugin-id>/plugin.json   installed plugins (watched for changes)
///       config/<plugin-id>.json           non-secret config values the user entered
///       state/<plugin-id>/                REDCAR_STATE_DIR, the plugin's own scratch space
///       state/<plugin-id>/.redcar/seen.json  event ids Redcar has already fired
///       runs/<run-id>.jsonl               raw Claude Code transcripts
public struct RedcarPaths: Sendable {
    public var root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `~/Library/Application Support/Redcar` on macOS.
    public static var `default`: RedcarPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".redcar")
        return RedcarPaths(root: base.appendingPathComponent("Redcar", isDirectory: true))
    }

    /// `~/Library/Application Support/Redcar`
    public static var applicationSupport: URL { RedcarPaths.default.root }

    /// `~/Library/Application Support/Redcar/plugins`. Plugins dropped here are picked up
    /// while the app is running.
    public static var plugins: URL { RedcarPaths.default.plugins }

    public var plugins: URL { root.appendingPathComponent("plugins", isDirectory: true) }
    public var config: URL { root.appendingPathComponent("config", isDirectory: true) }
    public var state: URL { root.appendingPathComponent("state", isDirectory: true) }
    public var runs: URL { root.appendingPathComponent("runs", isDirectory: true) }

    public func configFile(for pluginID: String) -> URL { config.appendingPathComponent("\(pluginID).json") }
    public func stateDirectory(for pluginID: String) -> URL { state.appendingPathComponent(pluginID, isDirectory: true) }

    public func createAll() throws {
        for dir in [plugins, config, state, runs] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
