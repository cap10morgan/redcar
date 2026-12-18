import Foundation
#if canImport(CoreServices)
import CoreServices
#endif

/// Calls `onChange` (debounced) when anything under `directory` changes,
/// including files inside plugin subfolders. Uses FSEvents on macOS and
/// falls back to polling a snapshot of modification dates elsewhere.
public final class DirectoryWatcher: @unchecked Sendable {
    public let directory: URL
    private let debounce: TimeInterval
    private let queue = DispatchQueue(label: "redcar.directory-watcher")
    private let onChange: @Sendable () -> Void
    private var pending: DispatchWorkItem?

    #if canImport(CoreServices)
    private var stream: FSEventStreamRef?
    #endif
    private var pollTimer: DispatchSourceTimer?
    private var lastSnapshot: [String: Date] = [:]

    public init(directory: URL, debounce: TimeInterval = 0.3, onChange: @escaping @Sendable () -> Void) {
        self.directory = directory
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if canImport(CoreServices)
        startFSEvents()
        #else
        startPolling(interval: 1.5)
        #endif
    }

    public func stop() {
        #if canImport(CoreServices)
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        #endif
        pollTimer?.cancel()
        pollTimer = nil
    }

    fileprivate func changed() {
        queue.async { [self] in
            pending?.cancel()
            let work = DispatchWorkItem { [onChange] in onChange() }
            pending = work
            queue.asyncAfter(deadline: .now() + debounce, execute: work)
        }
    }

    #if canImport(CoreServices)
    private func startFSEvents() {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue().changed()
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context,
            // FSEvents reports real paths; /var/folders and friends are symlinks.
            [directory.resolvingSymlinksInPath().path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.2, flags
        ) else {
            startPolling(interval: 1.5)
            return
        }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }
    #endif

    private func startPolling(interval: TimeInterval) {
        lastSnapshot = snapshot()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let now = self.snapshot()
            if now != self.lastSnapshot {
                self.lastSnapshot = now
                self.changed()
            }
        }
        t.resume()
        pollTimer = t
    }

    private func snapshot() -> [String: Date] {
        var out: [String: Date] = [:]
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return out }
        for case let url as URL in e {
            out[url.path] = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
        }
        return out
    }
}
