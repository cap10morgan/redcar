#if os(macOS)
import Foundation
import RedcarModel
import Synchronization

/// Writes Redcar's files in order on one background queue, so saving never makes the UI wait
/// and a later save can't be overtaken by an earlier one.
final class Disk: Sendable {
    let storage: Storage
    private let queue = DispatchQueue(label: "Redcar.disk", qos: .utility)
    private let problem = Mutex<(@Sendable (String) -> Void)?>(nil)

    init(_ storage: Storage) { self.storage = storage }

    /// Called at most once, from any thread, with words for a person.
    func onProblem(_ report: @escaping @Sendable (String) -> Void) { problem.withLock { $0 = report } }

    func save(_ value: some Encodable & Sendable, _ path: String) {
        perform { try $0.save(value, path) }
    }

    func saveList<T: Codable & Sendable>(_ list: [T], _ path: String) {
        perform { try $0.saveList(list, path) }
    }

    func remove(_ path: String) {
        queue.async { [storage] in storage.remove(path) }
    }

    /// Adds lines to a file of JSON lines. If Redcar stopped halfway through a line last time, the
    /// new lines start on a line of their own, so only the broken one is lost.
    func append(_ items: [TranscriptItem], to path: String) {
        perform { storage in
            let url = storage.url(path)
            var data = try Self.lines(items)
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: url)
                return
            }
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data("\n".utf8) { data = Data("\n".utf8) + data }
            }
            try handle.write(contentsOf: data)
        }
    }

    /// Everything in a transcript, with only the latest version of each entry, in the order they
    /// first appeared. Lines that can't be read are skipped. Rewrites the file when most of it is old versions,
    /// unless it holds something that a newer Redcar could read.
    func loadTranscript(_ path: String) async -> [TranscriptItem] {
        await withCheckedContinuation { continuation in
            queue.async { [storage] in
                let (items, lineCount, isAllRead) = Self.read(storage.url(path))
                if isAllRead, lineCount > 200, lineCount > items.count * 2, let data = try? Self.lines(items) {
                    try? data.write(to: storage.url(path), options: .atomic)
                }
                continuation.resume(returning: items)
            }
        }
    }

    /// Returns once everything asked for so far is on disk.
    func flush() { queue.sync {} }

    private func perform(_ work: @escaping @Sendable (Storage) throws -> Void) {
        queue.async { [self] in
            do {
                try work(storage)
            } catch {
                let report = problem.withLock { problem in defer { problem = nil }; return problem }
                report?("Redcar can’t save its files: \(error.localizedDescription)")
            }
        }
    }

    private static func lines(_ items: [TranscriptItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try items.reduce(into: Data()) { data, item in
            data.append(try encoder.encode(item))
            data.append(UInt8(ascii: "\n"))
        }
    }

    private static func read(_ url: URL) -> (items: [TranscriptItem], lineCount: Int, isAllRead: Bool) {
        guard let data = try? Data(contentsOf: url) else { return ([], 0, true) }
        let decoder = Storage.decoder
        var items: [TranscriptItem] = []
        var places: [String: Int] = [:]
        var isAllRead = true
        let lines = data.split(separator: UInt8(ascii: "\n"))
        for line in lines {
            guard let item = try? decoder.decode(TranscriptItem.self, from: Data(line)) else {
                // Half a line is what a crash leaves behind, and no loss.
                if JSONValue(data: Data(line)) != nil { isAllRead = false }
                continue
            }
            if let place = places[item.id] {
                items[place] = item
            } else {
                places[item.id] = items.count
                items.append(item)
            }
        }
        return (items, lines.count, isAllRead)
    }
}
#endif
