#if os(macOS)
import CoreServices
import Foundation

/// Tells when something changes in or under some folders, whoever changed it. Gives the folders in which
/// something changed, and whether macOS only knows that it was somewhere below.
@MainActor
final class FolderWatcher {
    var onChange: ([(path: String, below: Bool)]) -> Void = { _ in }
    private var folders: Set<String> = []
    private var stream: FSEventStreamRef?
    /// Up to where events have been seen, so that a new stream leaves none out.
    private var position: FSEventStreamEventId?

    /// Watches these instead of what it watched before. They must be real paths, without links.
    func watch(_ new: Set<String>) {
        guard new != folders else { return }
        let since = max(position ?? FSEventsGetCurrentEventId(), stream.map(FSEventStreamGetLatestEventId) ?? 0)
        stop()
        position = since
        folders = new
        guard !new.isEmpty else { return }
        let changed: FSEventStreamCallback = { _, watcher, _, paths, flags, _ in
            guard let watcher, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            let changes = paths.enumerated().map { (path: $1, below: flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0) }
            // The stream delivers on the main queue.
            MainActor.assumeIsolated { Unmanaged<FolderWatcher>.fromOpaque(watcher).takeUnretainedValue().changed(changes) }
        }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(nil, changed, &context, Array(new) as CFArray, since, 0.5, FSEventStreamCreateFlags(flags)) else { return }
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

    private func changed(_ changes: [(path: String, below: Bool)]) {
        // They end in a slash. An empty one only says that old events are over.
        let real = changes.filter { !$0.path.isEmpty }.map { (path: $0.path.count > 1 && $0.path.hasSuffix("/") ? String($0.path.dropLast()) : $0.path, below: $0.below) }
        if !real.isEmpty { onChange(real) }
    }
}
#endif
