import XCTest
@testable import RedcarCore

final class ChatSessionTests: XCTestCase {
    func testArguments() {
        XCTAssertEqual(ChatSession.arguments(resuming: "s1", extra: ["--model", "opus"]), [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--permission-prompt-tool", "stdio", "--disallowedTools", "AskUserQuestion",
            "--resume", "s1", "--model", "opus",
        ])
    }

    func testWireLines() throws {
        XCTAssertEqual(ChatSession.userMessageLine("hi"),
                       #"{"message":{"content":"hi","role":"user"},"parent_tool_use_id":null,"type":"user"}"#)
        let request = PermissionRequest(id: "r1", toolName: "Bash", summary: "ls", input: Data(#"{"command":"ls"}"#.utf8))
        XCTAssertEqual(ChatSession.permissionResponseLine(request, allow: true),
                       #"{"response":{"request_id":"r1","response":{"behavior":"allow","updatedInput":{"command":"ls"}},"subtype":"success"},"type":"control_response"}"#)
        XCTAssertTrue(ChatSession.permissionResponseLine(request, allow: false).contains(#""behavior":"deny""#))
    }

    func testParsesPermissionRequests() {
        let out = ClaudeStreamParser.parse(line: #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm -rf build"}}}"#)
        XCTAssertEqual(out.permissionRequests.map(\.id), ["r1"])
        XCTAssertEqual(out.permissionRequests.first?.summary, "rm -rf build")
        XCTAssertEqual(ClaudeStreamParser.parse(line: #"{"type":"control_cancel_request","request_id":"r1"}"#).cancelledRequestIDs, ["r1"])
    }

    /// A fake `claude` that asks permission on the first turn and answers each message.
    @MainActor
    func testChatsWithAFakeClaude() async throws {
        let root = try tempDir()
        let fake = root.appendingPathComponent("claude")
        try """
        #!/bin/sh
        echo "$@" > args
        read first
        echo "$first" > first
        echo '{"type":"system","subtype":"init","session_id":"abc"}'
        echo '{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"}}}'
        read answer
        echo "$answer" > answer
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"one"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"one","session_id":"abc"}'
        read second
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"two"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"two","session_id":"abc"}'
        read eof
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let chat = ChatSession(title: "t", workingDirectory: root, claude: fake)
        chat.send("hello")
        XCTAssertTrue(chat.isWorking)
        for _ in 0..<100 where chat.pendingPermissions.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        let request = try XCTUnwrap(chat.pendingPermissions.first)
        XCTAssertEqual(request.toolName, "Bash")

        chat.answer(request, allow: true)
        for _ in 0..<100 where chat.isWorking { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(chat.sessionID, "abc")
        XCTAssertTrue(chat.pendingPermissions.isEmpty)

        chat.send("again")
        for _ in 0..<100 where chat.isWorking { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(chat.entries.filter { $0.kind == .user || $0.kind == .text }.map(\.text), ["hello", "one", "again", "two"])

        let read = { (name: String) in try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertTrue(try read("args").contains("--permission-prompt-tool stdio"))
        XCTAssertTrue(try read("first").contains(#""content":"hello""#))
        XCTAssertTrue(try read("answer").contains(#""behavior":"allow""#))
        chat.close()
    }
}
