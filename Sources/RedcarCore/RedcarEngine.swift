import Foundation
import Observation

/// Wires plugins to the action runner: every new event becomes a Claude run.
/// The app holds one of these.
@MainActor
@Observable
public final class RedcarEngine {
    public let paths: RedcarPaths
    public let configStore: ConfigStore
    public let registry: PluginRegistry
    public let runner: ActionRunner

    public init(paths: RedcarPaths = .default, configStore: ConfigStore? = nil) {
        let store = configStore ?? .platformDefault(paths: paths)
        self.paths = paths
        self.configStore = store
        self.registry = PluginRegistry(paths: paths, configStore: store)
        self.runner = ActionRunner(paths: paths)
        registry.onEvent = { [weak self] plugin, event in
            guard let self, let m = plugin.manifest else { return }
            self.runner.handle(event: event, from: plugin, config: self.configStore.resolvedValues(for: m))
        }
    }

    public func start() {
        registry.start()
    }

    public func stop() {
        registry.stop()
    }
}

/// Copies plugin folders that ship inside the app into the plugins folder.
public enum BundledPlugins {
    /// Copies each subfolder of `source` that isn't installed yet. Never overwrites,
    /// so a user's edits to an installed plugin survive app updates.
    @discardableResult
    public static func installMissing(from source: URL, into plugins: URL) throws -> [String] {
        let fm = FileManager.default
        try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
        var installed: [String] = []
        for dir in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let target = plugins.appendingPathComponent(dir.lastPathComponent, isDirectory: true)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try fm.copyItem(at: dir, to: target)
            installed.append(dir.lastPathComponent)
        }
        return installed
    }
}
