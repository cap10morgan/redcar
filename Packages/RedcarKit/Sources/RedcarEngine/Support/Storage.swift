#if os(macOS)
import Foundation

/// Where Redcar keeps its files. Tests pass a temporary folder.
///
///     ~/Library/Application Support/io.github.cap10morgan.Redcar/
///       host.json  settings.json  projects.json  triggers.json  recent.json  summaries.json  trust.json
///       agents/<id>/agent.json       the Agent
///       agents/<id>/transcript.jsonl one TranscriptItem per line; the last line for an id wins
///       triggers/<id>.json           what each trigger has already seen
public struct Storage: Sendable {
    public var root: URL
    public init(root: URL) { self.root = root }

    public static let standard = Storage(root: URL.applicationSupportDirectory.appending(path: "io.github.cap10morgan.Redcar", directoryHint: .isDirectory))

    public func url(_ path: String) -> URL { root.appending(path: path) }

    /// Nil if the file isn't there. A file that can't be read is set aside, never overwritten.
    public func load<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        let url = url(path)
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try Self.decoder.decode(type, from: data)
        } catch {
            let aside = url.appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: aside)
            return nil
        }
    }

    public func save(_ value: some Encodable, _ path: String) throws {
        let url = url(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.encoder.encode(value).write(to: url, options: .atomic)
    }

    public func remove(_ path: String) { try? FileManager.default.removeItem(at: url(path)) }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
#endif
