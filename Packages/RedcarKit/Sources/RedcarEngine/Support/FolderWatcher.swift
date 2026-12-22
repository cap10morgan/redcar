#if os(macOS)
import CoreServices
import Foundation

/// Tells when something changes in or under some folders, whoever changed it.
@MainActor
final class FolderWatcher {
    /// Gets those of the folders in which something changed.
    var onChange: (Set<String>) -> Void = { _ in }
    private var folders: Set<String> = []
    private var stream: FSEventStreamRef?

    /// Watches these instead of what it watched before. They must be real paths, without links.
    func watch(_ new: Set<String>) {
        guard new != folders else { return }
        stop()
        folders = new
        guard !new.isEmpty else { return }
        let changed: FSEventStreamCallback = { _, watcher, _, paths, _, _ in
            guard let watcher, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            // The stream delivers on the main queue.
            MainActor.assumeIsolated { Unmanaged<FolderWatcher>.fromOpaque(watcher).takeUnretainedValue().changed(paths) }
        }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(nil, changed, &context, Array(new) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    func stop() {
        folders = []
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    isolated deinit { stop() }

    private func changed(_ paths: [String]) {
        let real = paths.filter { !Self.isNoise($0) }
        let hit = folders.filter { folder in real.contains { ($0 + "/").hasPrefix(folder + "/") } }
        if !hit.isEmpty { onChange(hit) }
    }

    /// Git writes objects and logs all the time. Nothing about a branch changes until a ref or an index does.
    static func isNoise(_ path: String) -> Bool { path.contains("/.git/objects") || path.contains("/.git/logs") }
}
#endif
