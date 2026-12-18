import Foundation

/// Remembers which event ids a plugin has already fired, across app restarts.
/// Kept at `state/<plugin-id>/.redcar/seen.json`, newest last, capped.
public final class SeenEventStore: @unchecked Sendable {
    public let file: URL
    public let limit: Int
    private var ids: [String] = []
    private var set: Set<String> = []
    private(set) public var exists: Bool
    private let lock = NSLock()

    public init(stateDirectory: URL, limit: Int = 5000) {
        self.file = stateDirectory.appendingPathComponent(".redcar/seen.json")
        self.limit = limit
        if let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            ids = stored
            set = Set(stored)
            exists = true
        } else {
            exists = false
        }
    }

    /// True if this id has not been seen before. Records it either way.
    @discardableResult
    public func insert(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard set.insert(id).inserted else { return false }
        ids.append(id)
        if ids.count > limit {
            let drop = ids.count - limit
            for old in ids.prefix(drop) { set.remove(old) }
            ids.removeFirst(drop)
        }
        return true
    }

    public func contains(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return set.contains(id)
    }

    public func save() {
        lock.lock()
        let snapshot = ids
        exists = true
        lock.unlock()
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    }

    public func reset() {
        lock.lock()
        ids = []
        set = []
        exists = false
        lock.unlock()
        try? FileManager.default.removeItem(at: file)
    }
}
