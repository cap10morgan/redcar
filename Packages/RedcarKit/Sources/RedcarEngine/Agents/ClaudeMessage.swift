#if os(macOS)
import Foundation

/// One line `claude -p --output-format stream-json` printed, reduced to what Redcar uses.
/// Unknown types and fields never fail: Claude Code adds them often.
enum ClaudeMessage: Hashable, Sendable {
    /// Printed at the start of every turn, not once per session.
    case turnStarted(session: String?, permissionMode: String?)
    case sessionState(SessionState)
    case permissionMode(String)
    /// A short phrase Claude Code wrote about what it is doing now.
    case progress(String)
    case assistant(Assistant)
    case toolResults([ToolResult], parent: String?)
    case textStarted(DraftKey)
    case textDelta(DraftKey, String)
    case thinking
    case toolRequest(ToolRequest)
    case requestCancelled(String)
    case response(Response)
    case sentMessage(uuid: String, SentState)
    case result(Result)
    case limit(Limit)
    /// Claude can't be reached, and Claude Code is about to try once more.
    case retrying(attempt: Int, most: Int)
    /// Everything still running in the background, replacing any earlier list.
    case backgroundTasks([BackgroundTask])
    case toolDenied(toolUseID: String)
    /// What a subagent reported, clean of the notes to Claude that its tool result is wrapped in.
    case taskFinished(toolUseID: String, summary: String)
    /// The conversation was summarised to make room.
    case compacted
    /// Nothing to show: hook output, replays of what we sent, and types we don't know.
    case ignored(String)

    enum SessionState: String, Sendable { case running, requiresAction = "requires_action", idle }
    enum SentState: String, Sendable { case queued, started, completed, cancelled }

    /// Streaming text and its final version share this: the message and the block within it.
    struct DraftKey: Hashable, Sendable {
        var message: String
        var index: Int
    }

    struct Assistant: Hashable, Sendable {
        var id: String
        var model: String?
        var blocks: [Block]
        /// The tool call of the subagent this came from; nil for the agent itself.
        var parent: String?
        /// Repeats the error that the result also carries.
        var isAPIError: Bool
        /// Tokens in the context window after this message. Nil if not reported.
        var contextTokens: Double?
    }

    enum Block: Hashable, Sendable {
        case text(String)
        case toolUse(ToolCall)
        case thinking
    }

    struct ToolCall: Hashable, Sendable {
        var id: String
        var name: String
        var input: JSONValue
    }

    struct ToolResult: Hashable, Sendable {
        var toolUseID: String
        var text: String
        var isError: Bool
        var wasDenied: Bool
    }

    /// Claude Code will not go on until this is answered.
    struct ToolRequest: Codable, Hashable, Sendable {
        var id: String
        var tool: String
        var input: JSONValue
        var toolUseID: String?
        /// Raw, so the one that is accepted can be sent back unchanged.
        var suggestions: [JSONValue]
    }

    struct Response: Hashable, Sendable {
        var requestID: String
        var body: JSONValue
        /// Set when Claude Code refused.
        var error: String?
    }

    struct Result: Hashable, Sendable {
        var isError: Bool
        var text: String?
        var errors: [String]
        var terminalReason: String?
        var startupFailure: String?
        var apiStatus: Int?
        /// What this turn cost, by itself. Nil in versions that only report the running total.
        var turnCost: Double?
        var totalCost: Double?
        /// Context window by model name.
        var contextWindows: [String: Double]

        var wasInterrupted: Bool { terminalReason?.hasPrefix("aborted") == true }
        var conversationIsMissing: Bool { startupFailure == "resume_target_not_found" }
    }

    struct Limit: Hashable, Sendable {
        var isReached: Bool
        var resetsAt: Date?
    }

    struct BackgroundTask: Hashable, Sendable {
        var id: String
        /// `local_bash` for commands; anything else is another agent.
        var type: String
        var description: String
    }
}

// MARK: - Decoding

extension ClaudeMessage {
    /// Nil when the line isn't a JSON object at all.
    init?(line: Data) {
        guard let json = JSONValue(data: line), json.object != nil else { return nil }
        self.init(json)
    }

    init(_ json: JSONValue) {
        let type = json["type"]?.string ?? ""
        let parent = json["parent_tool_use_id"]?.string
        self = switch type {
        case "system": Self.system(json)
        case "assistant": Self.assistant(json, parent: parent)
        case "user": Self.user(json, parent: parent)
        case "stream_event": parent == nil ? Self.stream(json) : .ignored(type)
        case "control_request": Self.request(json)
        case "control_cancel_request": json["request_id"]?.string.map(Self.requestCancelled) ?? .ignored(type)
        case "control_response": Self.response(json)
        case "command_lifecycle": Self.lifecycle(json)
        case "result": .result(Self.result(json))
        case "rate_limit_event": Self.limit(json)
        default: .ignored(type)
        }
    }

    private static func system(_ json: JSONValue) -> ClaudeMessage {
        let subtype = json["subtype"]?.string ?? ""
        switch subtype {
        case "init":
            return .turnStarted(session: json["session_id"]?.string, permissionMode: json["permissionMode"]?.string)
        case "session_state_changed":
            if let state = json["state"]?.string.flatMap(SessionState.init) { return .sessionState(state) }
        case "status":
            if let mode = json["permissionMode"]?.string { return .permissionMode(mode) }
        case "task_summary":
            if let detail = (json["detail"] ?? json["summary"])?.string, !detail.isEmpty { return .progress(detail) }
        case "background_tasks_changed":
            return .backgroundTasks((json["tasks"]?.array ?? []).compactMap { task in
                task["task_id"]?.string.map {
                    BackgroundTask(id: $0, type: task["task_type"]?.string ?? "", description: task["description"]?.string ?? "")
                }
            })
        case "permission_denied":
            if let id = json["tool_use_id"]?.string { return .toolDenied(toolUseID: id) }
        case "task_notification":
            if let id = json["tool_use_id"]?.string, let summary = json["summary"]?.string { return .taskFinished(toolUseID: id, summary: summary) }
        case "api_retry":
            if let attempt = json["attempt"]?.integer, let most = json["max_retries"]?.integer { return .retrying(attempt: attempt, most: most) }
        case "compact_boundary":
            return .compacted
        default: break
        }
        return .ignored("system/\(subtype)")
    }

    private static func assistant(_ json: JSONValue, parent: String?) -> ClaudeMessage {
        guard let message = json["message"] else { return .ignored("assistant") }
        let blocks: [Block] = (message["content"]?.array ?? []).compactMap { block in
            switch block["type"]?.string {
            case "text": return block["text"]?.string.map(Block.text)
            case "thinking", "redacted_thinking": return .thinking
            case "tool_use", "server_tool_use", "mcp_tool_use":
                guard let id = block["id"]?.string, let name = block["name"]?.string else { return nil }
                return .toolUse(ToolCall(id: id, name: name, input: block["input"] ?? [:]))
            default: return nil
            }
        }
        let model = message["model"]?.string
        let isSynthetic = model == "<synthetic>"
        return .assistant(Assistant(
            id: message["id"]?.string ?? json["uuid"]?.string ?? UUID().uuidString,
            model: isSynthetic ? nil : model,
            blocks: blocks,
            parent: parent,
            isAPIError: json["is_api_error_message"]?.bool ?? json["isApiErrorMessage"]?.bool ?? false,
            contextTokens: isSynthetic ? nil : message["usage"].flatMap(contextTokens)
        ))
    }

    private static func contextTokens(_ usage: JSONValue) -> Double? {
        let parts = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"].compactMap { usage[$0]?.number }
        let total = parts.reduce(0, +)
        return total > 0 ? total : nil
    }

    private static func user(_ json: JSONValue, parent: String?) -> ClaudeMessage {
        // Our own messages coming back, and text Claude Code wrote to itself. Neither is the user speaking.
        guard json["isReplay"]?.bool != true, let content = json["message"]?["content"]?.array else { return .ignored("user") }
        let denied = Set((json["tool_result_meta"]?.array ?? []).compactMap { meta in
            meta["permission_decision"]?["decision"]?.string == "reject" ? meta["id"]?.string : nil
        })
        let results = content.compactMap { block -> ToolResult? in
            guard block["type"]?.string == "tool_result", let id = block["tool_use_id"]?.string else { return nil }
            return ToolResult(toolUseID: id, text: plainText(block["content"]), isError: block["is_error"]?.bool ?? false, wasDenied: denied.contains(id))
        }
        return results.isEmpty ? .ignored("user") : .toolResults(results, parent: parent)
    }

    private static func plainText(_ content: JSONValue?) -> String {
        if let text = content?.string { return text }
        return (content?.array ?? []).compactMap { block -> String? in
            switch block["type"]?.string {
            case "text": block["text"]?.string
            case "image": "[Image]"
            case "tool_reference": block["tool_name"]?.string
            default: nil
            }
        }.joined(separator: "\n")
    }

    private static func stream(_ json: JSONValue) -> ClaudeMessage {
        guard let event = json["event"], let message = json["api_message_id"]?.string else { return .ignored("stream_event") }
        let key = DraftKey(message: message, index: event["index"]?.integer ?? 0)
        switch (event["type"]?.string, event["content_block"]?["type"]?.string, event["delta"]?["type"]?.string) {
        case ("content_block_start", "text", _): return .textStarted(key)
        case ("content_block_start", "thinking", _): return .thinking
        case ("content_block_delta", _, "text_delta"): return .textDelta(key, event["delta"]?["text"]?.string ?? "")
        default: return .ignored("stream_event")
        }
    }

    private static func request(_ json: JSONValue) -> ClaudeMessage {
        guard let id = json["request_id"]?.string, let request = json["request"],
              request["subtype"]?.string == "can_use_tool", let tool = request["tool_name"]?.string else {
            return .ignored("control_request")
        }
        return .toolRequest(ToolRequest(
            id: id, tool: tool, input: request["input"] ?? [:],
            toolUseID: request["tool_use_id"]?.string,
            suggestions: request["permission_suggestions"]?.array ?? []
        ))
    }

    private static func response(_ json: JSONValue) -> ClaudeMessage {
        guard let response = json["response"], let id = response["request_id"]?.string else { return .ignored("control_response") }
        let failed = response["subtype"]?.string == "error"
        return .response(Response(requestID: id, body: response["response"] ?? [:], error: failed ? response["error"]?.string ?? "Claude Code refused." : nil))
    }

    private static func lifecycle(_ json: JSONValue) -> ClaudeMessage {
        guard let uuid = json["command_uuid"]?.string, let state = json["state"]?.string.flatMap(SentState.init) else {
            return .ignored("command_lifecycle")
        }
        return .sentMessage(uuid: uuid, state)
    }

    private static func result(_ json: JSONValue) -> Result {
        let turnUsage = json["model_usage_since_last_result"]?.object
        let windows = (json["modelUsage"]?.object ?? [:]).compactMapValues { $0["contextWindow"]?.number }
        return Result(
            // A result that doesn't say is only a failure if it is one of the `error_` kinds.
            isError: json["is_error"]?.bool ?? (json["subtype"]?.string?.hasPrefix("error") ?? false),
            text: json["result"]?.string,
            errors: (json["errors"]?.array ?? []).compactMap(\.string),
            terminalReason: json["terminal_reason"]?.string,
            startupFailure: json["startup_failure_reason"]?.string,
            apiStatus: json["api_error_status"]?.integer,
            turnCost: turnUsage.map { $0.values.compactMap { $0["costUSD"]?.number }.reduce(0, +) },
            totalCost: json["total_cost_usd"]?.number,
            contextWindows: windows
        )
    }

    private static func limit(_ json: JSONValue) -> ClaudeMessage {
        guard let info = json["rate_limit_info"], let status = info["status"]?.string else { return .ignored("rate_limit_event") }
        let usesOverage = info["isUsingOverage"]?.bool ?? false
        return .limit(Limit(
            isReached: status == "rejected" && !usesOverage,
            resetsAt: info["resetsAt"]?.number.map { Date(timeIntervalSince1970: $0) }
        ))
    }
}
#endif
