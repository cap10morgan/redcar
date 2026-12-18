import Foundation

/// A JSON value, used for the free-form `data` of an event.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    /// Follows a dotted path such as `pr.number` or `labels.0`.
    public func value(at path: [String]) -> JSONValue? {
        guard let head = path.first else { return self }
        let rest = Array(path.dropFirst())
        switch self {
        case .object(let o): return o[head]?.value(at: rest)
        case .array(let a):
            guard let i = Int(head), a.indices.contains(i) else { return nil }
            return a[i].value(at: rest)
        default: return nil
        }
    }

    /// Text used when substituting into a prompt. Objects and arrays become JSON.
    public var templateText: String {
        switch self {
        case .string(let s): return s
        case .number(let d): return d.rounded() == d && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        case .bool(let b): return b ? "true" : "false"
        case .null: return ""
        case .object, .array:
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }
}

/// One line of a trigger's stdout.
public struct PluginEvent: Codable, Equatable, Sendable, Identifiable {
    /// Stable dedupe key. Redcar fires each id once per plugin.
    public var id: String
    /// Short text shown in the inbox.
    public var title: String
    public var url: String?
    public var data: JSONValue?

    public init(id: String, title: String, url: String? = nil, data: JSONValue? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.data = data
    }

    /// Parses one stdout line. Blank lines return nil; bad lines throw.
    public static func parse(line: String) throws -> PluginEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let event = try JSONDecoder().decode(PluginEvent.self, from: Data(trimmed.utf8))
        if event.id.isEmpty { throw ManifestError.invalid(["event id is empty"]) }
        return event
    }
}
