#if os(macOS)
import Foundation

/// The lines Redcar writes to a running `claude`.
enum ClaudeInput {
    /// `uuid` lets Claude Code report when it picks the message up, and lets us take it back.
    static func user(text: String, images: [Data], uuid: String) -> JSONValue {
        let content: JSONValue
        if images.isEmpty {
            content = .string(text)
        } else {
            var blocks: [JSONValue] = text.isEmpty ? [] : [["type": "text", "text": .string(text)]]
            blocks += images.map { image in
                ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType(of: image)), "data": .string(image.base64EncodedString())]]
            }
            content = .array(blocks)
        }
        return ["type": "user", "message": ["role": "user", "content": content], "parent_tool_use_id": nil, "uuid": .string(uuid)]
    }

    static func control(_ subtype: String, id: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
        var request = fields
        request["subtype"] = .string(subtype)
        return ["type": "control_request", "request_id": .string(id), "request": .object(request)]
    }

    static func allow(_ request: ClaudeMessage.ToolRequest, input: JSONValue? = nil, adding rule: JSONValue? = nil) -> JSONValue {
        var decision: [String: JSONValue] = ["behavior": "allow", "updatedInput": input ?? request.input]
        if let rule { decision["updatedPermissions"] = [rule] }
        return decide(request, .object(decision))
    }

    static func deny(_ request: ClaudeMessage.ToolRequest, message: String) -> JSONValue {
        decide(request, ["behavior": "deny", "message": .string(message)])
    }

    /// Answers go in under the exact text of each question, next to the original input.
    static func answer(_ request: ClaudeMessage.ToolRequest, answers: [String: String], response: String? = nil) -> JSONValue {
        var input = request.input.object ?? [:]
        input["answers"] = .object(answers.mapValues(JSONValue.string))
        if let response { input["response"] = .string(response) }
        return allow(request, input: .object(input))
    }

    private static func decide(_ request: ClaudeMessage.ToolRequest, _ decision: JSONValue) -> JSONValue {
        ["type": "control_response", "response": ["subtype": "success", "request_id": .string(request.id), "response": decision]]
    }

    static func mediaType(of image: Data) -> String {
        let start = [UInt8](image.prefix(12))
        if start.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if start.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if start.count == 12, start.starts(with: Array("RIFF".utf8)), Array(start[8...]) == Array("WEBP".utf8) { return "image/webp" }
        return "image/png"
    }
}
#endif
