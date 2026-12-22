#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct ClaudeMessageTests {
    /// What the real Claude Code printed in one captured session.
    private func capture(_ name: String) throws -> [ClaudeMessage] {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures/claude"))
        var lines = LineBuffer()
        return try lines.append(Data(contentsOf: url)).map { try #require(ClaudeMessage(line: $0)) }
    }

    private func results(_ messages: [ClaudeMessage]) -> [ClaudeMessage.Result] {
        messages.compactMap { if case .result(let result) = $0 { result } else { nil } }
    }

    private func requests(_ messages: [ClaudeMessage]) -> [ClaudeMessage.ToolRequest] {
        messages.compactMap { if case .toolRequest(let request) = $0 { request } else { nil } }
    }

    @Test func everyCapturedLineIsUnderstood() throws {
        let urls = try #require(Bundle.module.urls(forResourcesWithExtension: "jsonl", subdirectory: "Fixtures/claude"))
        #expect(urls.count > 60)
        // Kinds seen in the captures that carry nothing for us.
        let known: Set<String> = ["user", "stream_event", "system/status", "system/thinking_tokens", "system/task_started", "system/task_updated", "system/task_progress"]
        for url in urls {
            for message in try capture(url.deletingPathExtension().lastPathComponent) {
                if case .ignored(let type) = message { #expect(known.contains(type), "\(url.lastPathComponent): \(type)") }
            }
        }
    }

    @Test func questions() throws {
        let request = try #require(requests(try capture("ask_two")).first)
        #expect(request.tool == "AskUserQuestion")
        let questions = AgentWords.questions(in: request.input)
        #expect(questions.map(\.text) == ["Which color?", "Which size?"])
        #expect(questions.allSatisfy { $0.options.count >= 2 && !$0.allowsSeveral })
        #expect(AgentWords.questions(in: try #require(requests(try capture("ask_multi")).first).input).first?.allowsSeveral == true)
    }

    @Test func answersEchoTheInputUnderTheExactQuestion() throws {
        let request = try #require(requests(try capture("ask_single")).first)
        let answer = ClaudeInput.answer(request, answers: ["Which color?": "Blue"])
        let decision = answer["response"]?["response"]
        #expect(answer["response"]?["request_id"]?.string == request.id)
        #expect(decision?["behavior"] == "allow")
        #expect(decision?["updatedInput"]?["questions"] == request.input["questions"])
        #expect(decision?["updatedInput"]?["answers"] == ["Which color?": "Blue"])
    }

    @Test func alwaysAllowSendsOnlyTheNarrowRule() throws {
        let request = try #require(requests(try capture("perm_bash_suggest")).first)
        #expect(request.suggestions.count == 3)
        let rule = try #require(AgentWords.alwaysRule(in: request))
        let sent = ClaudeInput.allow(request, adding: rule)["response"]?["response"]?["updatedPermissions"]?.array
        #expect(sent == [rule])
        #expect(rule["type"] == "addRules")
        let permission = AgentWords.permission(for: request)
        #expect(permission.detail == "mkdir one")
        #expect(permission.alwaysRule == "Bash(mkdir one *)")
        #expect(permission.alwaysRules == ["Bash(mkdir one *)"])
        // Writing a file only comes with "accept all edits", which is never offered as a rule.
        let write = try #require(requests(try capture("perm_write_suggest")).first)
        #expect(AgentWords.permission(for: write).alwaysRule == nil)
    }

    @Test func plans() throws {
        let plans = requests(try capture("plan_mode")).filter { $0.tool == "ExitPlanMode" }
        #expect(plans.count == 2)
        #expect(plans.first?.input["plan"]?.string?.hasPrefix("# Plan: Add LICENSE") == true)
    }

    @Test func failureIsJudgedByTheFlagNotTheSubtype() throws {
        let badModel = try #require(results(try capture("bad_model")).last)
        #expect(badModel.isError)
        #expect(AgentWords.failure(badModel).contains("no-such-model-1"))
        #expect(AgentWords.failure(try #require(results(try capture("max_budget")).last)) == "It reached its spending limit.")
        #expect(AgentWords.failure(try #require(results(try capture("max_turns")).last)) == "It reached its limit on turns.")
        let missing = try #require(results(try capture("resume_bad_id")).last)
        #expect(missing.isError && missing.conversationIsMissing)
        for name in ["interrupt_text", "interrupt_running_tool", "interrupt_pending_question", "perm_deny_interrupt"] {
            #expect(results(try capture(name)).contains { $0.wasInterrupted }, "\(name)")
        }
        #expect(results(try capture("ask_single")).allSatisfy { !$0.isError && !$0.wasInterrupted && ($0.turnCost ?? 0) > 0 })
    }

    @Test func queuedAndWithdrawnMessages() throws {
        func states(_ name: String) throws -> [ClaudeMessage.SentState] {
            try capture(name).compactMap { if case .sentMessage(_, let state) = $0 { state } else { nil } }
        }
        #expect(try states("cancel_async").prefix(2) == [.queued, .cancelled])
        #expect(try states("interrupt_queued_cancel") == [.queued, .cancelled])
        #expect(try states("midturn_tool") == [.queued, .started, .completed])
    }

    @Test func subagentsAndBackgroundWork() throws {
        let messages = try capture("subagent_permission")
        #expect(messages.contains { if case .assistant(let message) = $0 { message.parent != nil } else { false } })
        #expect(messages.contains { if case .toolResults(_, let parent) = $0 { parent != nil } else { false } })
        let lists = try capture("background_task").compactMap { if case .backgroundTasks(let tasks) = $0 { tasks } else { nil } }
        #expect(lists.map(\.count) == [1, 0])
        #expect(lists.first?.first?.type == "local_bash")
    }

    @Test func streamedTextAddsUpToTheFinalMessage() throws {
        var drafts: [ClaudeMessage.DraftKey: String] = [:]
        var finals: [String] = []
        for message in try capture("partial") {
            switch message {
            case .textDelta(let key, let text): drafts[key, default: ""] += text
            case .assistant(let message): finals += message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }
            default: break
            }
        }
        #expect(!finals.isEmpty)
        #expect(Set(drafts.values) == Set(finals))
    }

    @Test func ourOwnMessagesComingBackAreNotTheUserSpeaking() throws {
        for message in try capture("set_mode_model") {
            if case .toolResults(let results, _) = message { #expect(results.allSatisfy { $0.toolUseID.hasPrefix("toolu_") }) }
        }
        let modes = try capture("set_mode_model").compactMap { if case .permissionMode(let mode) = $0 { mode } else { nil } }
        #expect(modes == ["acceptEdits", "plan", "default", "auto", "acceptEdits"])
        #expect(try capture("set_mode_model").contains { if case .response(let response) = $0 { response.error?.contains("not found") == true } else { false } })
    }

    @Test func badLinesDoNoHarm() {
        #expect(ClaudeMessage(line: Data("oops".utf8)) == nil)
        #expect(ClaudeMessage(line: Data("[1]".utf8)) == nil)
        for text in ["{}", #"{"type":7}"#, #"{"type":"assistant"}"#, #"{"type":"control_request","request":{}}"#, #"{"type":"rate_limit_event"}"#, #"{"type":"system","subtype":"session_state_changed","state":"dancing"}"#] {
            guard case .ignored? = ClaudeMessage(line: Data(text.utf8)) else { Issue.record("\(text)"); continue }
        }
        let huge = #"{"type":"stream_event","api_message_id":"a","event":{"type":"content_block_start","index":1e300,"content_block":{"type":"text"}}}"#
        #expect(ClaudeMessage(line: Data(huge.utf8)) == .textStarted(.init(message: "a", index: 0)))
    }

    @Test func halfAnEmojiDoesNotLoseTheMessage() {
        let line = Data(#"{"a":"cut \ud83d here","b":"\ud83d\ude00","c":"\\ud83d","d":"\ude00"}"#.utf8)
        #expect(JSONValue(data: line) == ["a": "cut \u{FFFD} here", "b": "😀", "c": "\\ud83d", "d": "\u{FFFD}"])
    }

    @Test func jsonSurvivesAnEcho() throws {
        let text = #"{"big":12345678901234567,"half":1.5,"list":[true,null,0,1],"text":"a/b \"c\" é"}"#
        let value = try #require(JSONValue(data: Data(text.utf8)))
        #expect(JSONValue(data: value.data()) == value)
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value)) == value)
        #expect(value["list"]?.array == [true, nil, .int(0), .int(1)])
        #expect(value["big"] == .int(12_345_678_901_234_567))
    }

    @Test func limits() throws {
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1900000000,"isUsingOverage":false}}"#
        #expect(ClaudeMessage(line: Data(line.utf8)) == .limit(.init(isReached: true, resetsAt: Date(timeIntervalSince1970: 1_900_000_000))))
        let limits = try capture("ask_single").compactMap { if case .limit(let limit) = $0 { limit } else { nil } }
        #expect(limits.allSatisfy { !$0.isReached })
    }

    @Test func linesAreSplitWhereverTheChunksFall() {
        let whole = Data("one\n\ntwo\r\nthree".utf8)
        for size in 1...whole.count {
            var buffer = LineBuffer()
            var lines: [Data] = []
            for start in stride(from: 0, to: whole.count, by: size) { lines += buffer.append(whole[start..<min(start + size, whole.count)]) }
            if let rest = buffer.takeRest() { lines.append(rest) }
            #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["one", "two\r", "three"])
        }
    }
}
#endif
