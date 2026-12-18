import Foundation

/// One readable line of a Claude Code run, for the output view.
public struct RunEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// What the user typed in a chat.
        case user
        /// Claude's own words.
        case text
        /// A tool call. `detail` is the most telling argument (command, file path...).
        case toolUse(name: String)
        case toolResult(isError: Bool)
        /// Session start, permission denials, stderr and other notes.
        case note
        case error
        /// The final answer.
        case result(isError: Bool)
    }

    public let id = UUID()
    public var kind: Kind
    public var text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    public static func == (a: RunEntry, b: RunEntry) -> Bool { a.kind == b.kind && a.text == b.text }
}

/// Claude Code asking whether it may run a tool (`--permission-prompt-tool stdio`).
public struct PermissionRequest: Identifiable, Equatable, Sendable {
    /// The control request id the answer must echo.
    public let id: String
    public let toolName: String
    /// The most telling argument, as in a tool-use entry.
    public let summary: String
    /// The tool input as JSON, handed back unchanged when the user allows it.
    public let input: Data
}

/// Turns `claude -p --output-format stream-json --verbose` lines into `RunEntry`s.
///
/// Only the fields Redcar shows are read; unknown message types are skipped so a
/// newer Claude Code doesn't break the view.
public enum ClaudeStreamParser {
    public struct Output: Equatable {
        public var entries: [RunEntry] = []
        public var sessionID: String?
        public var costUSD: Double?
        public var finalResult: String?
        public var isError: Bool?
        public var permissionRequests: [PermissionRequest] = []
        /// Permission requests Claude Code gave up on (the turn was interrupted).
        public var cancelledRequestIDs: [String] = []
    }

    public static func parse(line: String) -> Output {
        var out = Output()
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return out }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            out.entries.append(RunEntry(.note, trimmed))
            return out
        }
        let type = obj["type"] as? String
        switch type {
        case "system":
            if obj["subtype"] as? String == "init" {
                out.sessionID = obj["session_id"] as? String
                let model = obj["model"] as? String
                out.entries.append(RunEntry(.note, "Session started" + (model.map { " (\($0))" } ?? "")))
            } else if obj["subtype"] as? String == "permission_denied" {
                out.entries.append(RunEntry(.note, "Permission denied: \(describe(obj))"))
            }
        case "assistant":
            for block in contentBlocks(obj) {
                switch block["type"] as? String {
                case "text":
                    if let t = block["text"] as? String, !t.isEmpty { out.entries.append(RunEntry(.text, t)) }
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    let input = block["input"] as? [String: Any] ?? [:]
                    out.entries.append(RunEntry(.toolUse(name: name), toolSummary(name: name, input: input)))
                default:
                    break
                }
            }
        case "user":
            for block in contentBlocks(obj) where block["type"] as? String == "tool_result" {
                let isError = block["is_error"] as? Bool ?? false
                out.entries.append(RunEntry(.toolResult(isError: isError), preview(of: block["content"])))
            }
        case "result":
            let isError = (obj["is_error"] as? Bool ?? false) || (obj["subtype"] as? String).map { $0 != "success" } ?? false
            out.isError = isError
            out.costUSD = obj["total_cost_usd"] as? Double
            out.sessionID = obj["session_id"] as? String
            let text = obj["result"] as? String ?? (isError ? "Run failed (\(obj["subtype"] as? String ?? "error"))" : "")
            out.finalResult = text
            if let denials = obj["permission_denials"] as? [[String: Any]], !denials.isEmpty {
                let names = denials.compactMap { $0["tool_name"] as? String }
                out.entries.append(RunEntry(.note, "Denied \(denials.count) tool call(s): \(names.joined(separator: ", "))"))
            }
            out.entries.append(RunEntry(.result(isError: isError), text))
        case "control_request":
            let request = obj["request"] as? [String: Any] ?? [:]
            if request["subtype"] as? String == "can_use_tool", let id = obj["request_id"] as? String {
                let name = request["tool_name"] as? String ?? "tool"
                let input = request["input"] as? [String: Any] ?? [:]
                out.permissionRequests.append(PermissionRequest(
                    id: id,
                    toolName: name,
                    summary: toolSummary(name: name, input: input),
                    input: (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
                ))
            }
        case "control_cancel_request":
            if let id = obj["request_id"] as? String { out.cancelledRequestIDs.append(id) }
        default:
            break
        }
        return out
    }

    private static func contentBlocks(_ obj: [String: Any]) -> [[String: Any]] {
        (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    static func toolSummary(name: String, input: [String: Any]) -> String {
        for key in ["command", "file_path", "path", "pattern", "url", "description", "prompt"] {
            if let v = input[key] as? String, !v.isEmpty { return truncate(v, 300) }
        }
        return ""
    }

    private static func preview(of content: Any?) -> String {
        if let s = content as? String { return truncate(s, 500) }
        if let blocks = content as? [[String: Any]] {
            return truncate(blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"), 500)
        }
        return ""
    }

    private static func describe(_ obj: [String: Any]) -> String {
        (obj["tool_name"] as? String) ?? (obj["message"] as? String) ?? ""
    }

    private static func truncate(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n)) + "…" : s
    }
}
