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
    /// Chats the user opened, oldest first. Each shows in its own window.
    public private(set) var chats: [ChatSession] = []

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
        chats.forEach { $0.close() }
    }

    /// Starts a chat with Claude Code in `directory` and sends `firstMessage`.
    public func startChat(title: String, in directory: URL, firstMessage: String) throws -> ChatSession {
        guard let claude = runner.claudeExecutable() else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "Couldn't find the claude command. Install Claude Code or set its path in Settings.",
            ])
        }
        let chat = ChatSession(title: title, workingDirectory: directory, claude: claude)
        chats.append(chat)
        chat.send(firstMessage)
        return chat
    }

    public func chat(id: ChatSession.ID) -> ChatSession? {
        chats.first { $0.id == id }
    }
}

/// Keeps the plugins that ship inside the app installed and up to date.
public enum BundledPlugins {
    /// Written into each installed copy: the checksum of what was installed, so a later
    /// launch can tell an untouched copy (safe to update) from one the user edited (kept).
    static let marker = ".redcar-bundled"

    /// Installs each bundled plugin that's missing and updates each one that changed in the
    /// app, unless the user edited the installed copy. Copies from before this marker
    /// existed are backed up to `plugins/.backup/` and then updated. Returns the ids
    /// installed or updated.
    @discardableResult
    public static func install(from source: URL, into plugins: URL) throws -> [String] {
        let fm = FileManager.default
        try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
        var changed: [String] = []
        for dir in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let name = dir.lastPathComponent
            let target = plugins.appendingPathComponent(name, isDirectory: true)
            let bundled = checksum(of: dir)
            if fm.fileExists(atPath: target.path) {
                let markerURL = target.appendingPathComponent(marker)
                if let installed = try? String(contentsOf: markerURL, encoding: .utf8) {
                    let untouched = checksum(of: target) == installed
                    guard untouched, installed != bundled else { continue }
                    try fm.removeItem(at: target)
                } else {
                    let backup = plugins.appendingPathComponent(".backup", isDirectory: true)
                    try fm.createDirectory(at: backup, withIntermediateDirectories: true)
                    let stamp = Int(Date().timeIntervalSince1970)
                    try fm.moveItem(at: target, to: backup.appendingPathComponent("\(name)-\(stamp)"))
                }
            }
            // Copy beside the target and swap it in, so the folder watcher never loads a
            // half-copied plugin.
            let staging = plugins.appendingPathComponent(".installing-\(name)", isDirectory: true)
            try? fm.removeItem(at: staging)
            try fm.copyItem(at: dir, to: staging)
            try bundled.write(to: staging.appendingPathComponent(marker), atomically: true, encoding: .utf8)
            try fm.moveItem(at: staging, to: target)
            changed.append(name)
        }
        return changed
    }

    /// FNV-1a over every file's relative path and bytes, ignoring the marker itself.
    static func checksum(of dir: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ bytes: some Sequence<UInt8>) {
            for b in bytes { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
        }
        let root = dir.standardizedFileURL.path
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { (rel: String($0.standardizedFileURL.path.dropFirst(root.count)), url: $0) }
            .filter { $0.rel != "/" + marker }
            .sorted { $0.rel < $1.rel }
        for f in files {
            mix(f.rel.utf8)
            mix([0])
            mix((try? Data(contentsOf: f.url)) ?? Data())
            mix([0])
        }
        return String(hash, radix: 16)
    }
}
