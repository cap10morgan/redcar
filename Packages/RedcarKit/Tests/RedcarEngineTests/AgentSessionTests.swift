#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// One agent with a stand-in for Claude Code, driven the way a viewer drives it.
@MainActor
@Suite struct AgentSessionTests {
    private func tools(_ items: [TranscriptItem]) -> [TranscriptItem.ToolUse] {
        items.compactMap { if case .tool(let use) = $0.kind { use } else { nil } }
    }

    private func texts(_ items: [TranscriptItem]) -> [String] {
        items.compactMap { item in
            switch item.kind {
            case .user(let text, let by, _): by.map { "\($0)> \(text)" } ?? "> \(text)"
            case .assistant(let text): text
            case .note(let text): "(\(text))"
            case .problem(let text): "!\(text)"
            case .tool: nil
            }
        }
    }

    @Test func aTurnFromStartToFinish() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say I fixed it. It took a while.", mode: .manual)
            try await host.wait(id, .finished)
            let agent = host.agent(id)
            #expect(agent.activity == "I fixed it.")
            #expect(agent.outcome == "I fixed it. It took a while.")
            #expect(agent.isUnread && agent.request == nil)
            #expect(abs((agent.costUSD ?? 0) - 0.01) < 1e-9)
            #expect(agent.contextUsed == 0.5)
            #expect(try await texts(host.transcript(id)) == ["> say I fixed it. It took a while.", "I fixed it. It took a while."])

            let arguments = try #require(host.launches.first)
            #expect(arguments.starts(with: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--permission-prompt-tool", "stdio", "--include-partial-messages"]))
            #expect(arguments.contains("--session-id") && !arguments.contains("--resume"))
            #expect(arguments.firstIndex(of: "--permission-mode").map { arguments[$0 + 1] } == "manual")
            #expect(host.log.first?["states"] == "1")
            #expect(agent.claudeSession == arguments.firstIndex(of: "--session-id").map { arguments[$0 + 1] })
        }
    }

    @Test func aFollowUpUsesTheSameProcessAndAddsUpCost() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say One")
            try await host.wait(id, .finished)
            try await host.say(id, "say Two")
            #expect(host.agent(id).state == .working)
            #expect(!host.agent(id).isUnread)
            try await host.wait("the second turn") { host.agent(id).outcome == "Two" && host.agent(id).state == .finished }
            #expect(host.launches.count == 1)
            #expect(abs((host.agent(id).costUSD ?? 0) - 0.02) < 1e-9)
        }
    }

    @Test func anIdleProcessEndsAndTheNextMessageResumes() async throws {
        try await withHost(TestHost(idleLimit: .milliseconds(50))) { host in
            let id = try await host.start("say One")
            try await host.wait(id, .finished)
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
            #expect(host.agent(id).state == .finished)
            try await host.say(id, "say Two")
            try await host.wait("the second turn") { host.agent(id).outcome == "Two" }
            #expect(host.launches.count == 2)
            let session = try #require(host.agent(id).claudeSession)
            #expect(host.launches[1].firstIndex(of: "--resume").map { host.launches[1][$0 + 1] } == session)
        }
    }

    @Test func aQuestionIsAnsweredWithAChoice() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask Which color?")
            try await host.wait(id, .waiting)
            guard case .questions(let questions)? = host.agent(id).request?.kind else { Issue.record("No question"); return }
            #expect(questions.first?.text == "Which color?")
            #expect(host.agent(id).activity == "Which color?")
            try await host.reply(id, .answers(["Which color?": ["Blue"]]))
            try await host.wait(id, .finished)
            #expect(host.decisions.first?["updatedInput"]?["answers"] == ["Which color?": "Blue"])
            #expect(host.decisions.first?["updatedInput"]?["questions"]?.array?.count == 1)
            #expect(host.agent(id).outcome == "You chose Blue")
            let items = try await host.transcript(id)
            #expect(texts(items) == ["> ask Which color?", "> Blue", "You chose Blue"])
            #expect(tools(items).map(\.status) == [.done])
        }
    }

    @Test func severalQuestionsNeedAnAnswerEach() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("askmany")
            try await host.wait(id, .waiting)
            await #expect(throws: HostError.self) { try await host.reply(id, .answers(["First?": ["Yes"]])) }
            await #expect(throws: HostError.self) { try await host.reply(id, .allow) }
            #expect(host.agent(id).state == .waiting)
            try await host.reply(id, .text("Whatever you like"))
            try await host.wait(id, .finished)
            #expect(host.decisions.first?["updatedInput"]?["response"] == "Whatever you like")
        }
    }

    @Test func imagesInAnAnswerGoAheadOfIt() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask")
            try await host.wait(id, .waiting)
            try await host.reply(id, .text("Like this", images: [Data([0xFF, 0xD8, 0xFF, 0])]))
            try await host.wait("both to arrive") { host.decisions.count == 1 }
            let image = try #require(host.log.firstIndex { $0["message"]?["content"]?.array?.contains { $0["type"] == "image" } == true })
            let answer = try #require(host.log.firstIndex { $0["type"] == "control_response" })
            #expect(image < answer)
            #expect(host.log[image]["message"]?["content"]?.array?.last?["source"]?["media_type"] == "image/jpeg")
        }
    }

    @Test func aPermissionIsAllowedOnceDeniedOrAllowedForGood() async throws {
        try await withHost(TestHost()) { host in
            let once = try await host.start("permit mkdir a")
            try await host.wait(once, .waiting)
            guard case .permission(let permission)? = host.agent(once).request?.kind else { Issue.record("No request"); return }
            #expect(permission == .init(tool: "Bash", detail: "mkdir a", alwaysRule: "Bash(mkdir a *)", alwaysRules: ["Bash(mkdir a *)"]))
            try await host.reply(once, .allow)
            try await host.wait(once, .finished)
            #expect(host.decisions[0]["behavior"] == "allow")
            #expect(host.decisions[0]["updatedPermissions"] == nil)

            let always = try await host.start("permit mkdir b")
            try await host.wait(always, .waiting)
            try await host.reply(always, .allowAlways)
            try await host.wait(always, .finished)
            let sent = try #require(host.decisions[1]["updatedPermissions"]?.array)
            #expect(sent.count == 1 && sent[0]["type"] == "addRules")

            let never = try await host.start("permit mkdir c")
            try await host.wait(never, .waiting)
            try await host.reply(never, .deny(reason: "Use the old folder"))
            try await host.wait(never, .finished)
            #expect(host.decisions[2] == ["behavior": "deny", "message": "Use the old folder"])

            let noRule = try await host.start("write")
            try await host.wait(noRule, .waiting)
            await #expect(throws: HostError.self) { try await host.reply(noRule, .allowAlways) }
            #expect(host.agent(noRule).state == .waiting)
        }
    }

    @Test func aPlanIsRevisedOrApproved() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("plan # Do it", mode: .plan)
            try await host.wait(id, .waiting)
            #expect(host.agent(id).request?.kind == .plan("# Do it"))
            try await host.reply(id, .text("Shorter"))
            try await host.wait(id, .finished)
            #expect(host.decisions[0] == ["behavior": "deny", "message": "Shorter"])
            #expect(try await texts(host.transcript(id)).contains("# Do it"))
        }
    }

    @Test func aPlainQuestionWaitsAndAMessageAnswersIt() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say I found nine things.\n\nWhat should I do with them?")
            try await host.wait(id, .waiting)
            #expect(host.agent(id).request?.kind == .message("What should I do with them?"))
            #expect(host.agent(id).outcome == "I found nine things.\n\nWhat should I do with them?")
            try await host.reply(id, .text("say Posted"))
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "Posted")
        }
    }

    @Test func anAnswerToAClosedRequestIsRefused() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask")
            try await host.wait(id, .waiting)
            let old = host.agent(id).request?.id
            try await host.reply(id, .text("then ask Really?"))
            try await host.wait("the next question") { host.agent(id).request?.summary == "Really?" }
            for reply in [Reply.answers(["Really?": ["Red"]]), .allow, .text("Red")] {
                await #expect(throws: HostError.self) { _ = try await host.client.perform(.reply(id, reply, requestID: old)) }
            }
            // A yes that doesn't say to what is refused too.
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.reply(id, .allow, requestID: nil)) }
            #expect(host.agent(id).request?.summary == "Really?")
        }
    }

    @Test func messagesWhileWorkingQueueAndCanBeTakenBack() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("slow")
            try await host.wait("the tool") { host.agent(id).activity == "Running the tests" }
            try await host.say(id, "say Later")
            try await host.say(id, "say Never")
            #expect(host.agent(id).queuedMessages == ["say Later", "say Never"])
            #expect(host.agent(id).state == .working)
            #expect(try await host.client.perform(.unqueueMessage(id, "say Never")) == .message("say Never", images: []))
            #expect(host.agent(id).queuedMessages == ["say Later"])
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.unqueueMessage(id, "say Never")) }

            _ = try await host.client.perform(.interrupt(id))
            try await host.wait(id, .stopped)
            #expect(host.agent(id).activity == "Stopped by you")
            #expect(host.agent(id).queuedMessages.isEmpty)
            let items = try await host.transcript(id)
            #expect(texts(items) == ["> slow", "Working on it", "(Not sent: say Later)", "(Stopped by you)"])
            #expect(tools(items).map(\.status) == [.failed])
            #expect(host.log.contains { $0["request"]?["subtype"] == "interrupt" && $0["request"]?["cancel_queued"] == true })

            // The conversation goes on in the same process.
            try await host.say(id, "say Back")
            try await host.wait(id, .finished)
            #expect(host.launches.count == 1)
        }
    }

    @Test func stoppingWhileItAsks() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask")
            try await host.wait(id, .waiting)
            _ = try await host.client.perform(.stop(id))
            try await host.wait(id, .stopped)
            #expect(host.agent(id).request == nil)
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
            #expect(host.agent(id).state == .stopped)
        }
    }

    @Test func stopWorksEvenIfClaudeIsNotListening() async throws {
        try await withHost(TestHost(stopPatience: .milliseconds(100))) { host in
            let id = try await host.start("deaf")
            try await host.wait("the tool") { host.agent(id).activity == "Wait a long time" || host.agent(id).activity == "Waiting a long time" }
            _ = try await host.client.perform(.interrupt(id))
            try await host.wait(id, .stopped)
            _ = try await host.client.perform(.resume(id))
            try await host.wait("the resumed turn") { host.said.last == "Continue where you left off." && host.agent(id).state == .finished }
            #expect(host.launches.last?.contains("--resume") == true)
        }
    }

    @Test func aCrashMidTurnIsAFailureThatCanBeResumed() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("crash")
            try await host.wait(id, .failed)
            #expect(host.agent(id).outcome == "Claude Code quit unexpectedly: something broke badly")
            #expect(try await texts(host.transcript(id)) == ["> crash", "About to go", "!Claude Code quit unexpectedly: something broke badly"])
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .finished)
            #expect(host.launches.last?.contains("--resume") == true)
        }
    }

    @Test func errorsLimitsAndLostConversations() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await withHost(TestHost(now: { now })) { host in
            let failed = try await host.start("error The model is gone")
            try await host.wait(failed, .failed)
            #expect(host.agent(failed).outcome == "The model is gone")

            let limited = try await host.start("limit 1800003600")
            try await host.wait(limited, .stopped)
            #expect(host.agent(limited).limitedUntil == now.addingTimeInterval(3600))
            #expect(host.agent(limited).activity.hasPrefix("Limited until"))
            _ = try await host.client.perform(.resume(limited))
            try await host.wait(limited, .finished)
            #expect(host.agent(limited).limitedUntil == nil)
        }
    }

    @Test func anUnreachableClaudeIsSaidToBe() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("offline 3")
            try await host.wait("the news") { host.agent(id).activity == "Can’t reach Claude, trying again (3 of 10)" }
            let once = try await host.start("offline 1")
            try await host.wait("the prompt to be read") { host.said.contains("offline 1") }
            try await Task.sleep(for: .milliseconds(300))
            #expect(!host.agent(once).activity.contains("reach"))
            for id in [id, once] { _ = try await host.client.perform(.stop(id)) }
        }
    }

    @Test func aMissingConversationIsSaidPlainlyAndOffersNothing() async throws {
        let host = try TestHost()
        let id = try await host.start("say Hello")
        try await host.wait(id, .finished)
        await host.engine.shutdown()
        // As if Claude Code had cleaned up its old sessions.
        let path = SavedAgent.path(id)
        var saved = try #require(host.engine.disk.storage.load(SavedAgent.self, path))
        saved.agent.claudeSession = "00000000-0000-4000-8000-000000000000"
        try host.engine.disk.storage.save(saved, path)

        try await withHost(TestHost(reusing: host)) { host in
            try await host.say(id, "say More")
            try await host.wait(id, .failed)
            #expect(host.agent(id).outcome?.contains("no longer has this conversation") == true)
            #expect(host.agent(id).claudeSession == nil)
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.resume(id)) }
            // Its process takes a moment to end.
            await #expect(throws: HostError.self) { try await host.say(id, "say Again") }
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
            #expect(host.agent(id).outcome?.contains("no longer has this conversation") == true)
        }
    }

    @Test func subagentsInTheBackgroundKeepItWorking() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("subagent")
            try await host.wait("the wait") { host.agent(id).activity == "Waiting for a subagent: Look around" }
            #expect(host.agent(id).state == .working)
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "All done")
            #expect(host.engine.state.recent.count { $0.kind == .finished } == 1)
        }
    }

    @Test func stoppingAnAgentThatOnlyWaitsForItsSubagent() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("delegate")
            try await host.wait("the wait") { host.agent(id).activity == "Waiting for a subagent: Take for ever" }
            _ = try await host.client.perform(.interrupt(id))
            try await host.wait(id, .stopped)
            #expect(host.agent(id).activity == "Stopped by you")
            #expect(!host.log.contains { $0["request"]?["subtype"] == "interrupt" })
        }
    }

    /// Real sessions, played back by the stand-in.
    @Test func capturedSessionsReadWell() async throws {
        try await withHost(TestHost()) { host in
            // A subagent's own steps stay out of the conversation, but its permission is asked for.
            let subagent = try await host.start("replay subagent_permission")
            try await host.wait(subagent, .waiting)
            #expect(host.agent(subagent).activity == "Wants to run mkdir subx")
            try await host.reply(subagent, .allow)
            try await host.wait(subagent, .finished)
            let items = try await host.transcript(subagent)
            #expect(tools(items).map(\.name) == ["Agent"])
            #expect(tools(items).first?.detail == "Run mkdir subx" && tools(items).first?.status == .done)
            #expect(tools(items).first?.output?.hasPrefix("`mkdir subx` succeeded") == true)
            #expect(texts(items).count == 2)

            // Claude speaks up by itself when a background command is done.
            let background = try await host.start("replay background_task")
            try await host.wait("both turns") { host.agent(background).outcome == "noticed" }
            #expect(try await texts(host.transcript(background)) == ["> replay background_task", "started", "noticed"])

            // One permission at a time, though Claude asked for two things at once.
            let parallel = try await host.start("replay parallel_permissions")
            try await host.wait(parallel, .waiting)
            let first = host.agent(parallel).request
            try await host.reply(parallel, .allow)
            try await host.wait("the second one") { host.agent(parallel).request != nil && host.agent(parallel).request != first }
            try await host.reply(parallel, .allow)
            try await host.wait(parallel, .finished)
            #expect(try await tools(host.transcript(parallel)).allSatisfy { $0.status == .done })

            // Streamed text appears once, not as a draft and again as a message.
            let partial = try await host.start("replay partial")
            try await host.wait("the end") { [.finished, .waiting].contains(host.agent(partial).state) }
            let said = try await texts(host.transcript(partial))
            #expect(Set(said).count == said.count)

            for name in ["max_turns", "bad_model", "max_budget"] {
                let id = try await host.start("replay \(name)")
                try await host.wait(id, .failed)
            }
        }
    }

    @Test func oddOutputAndTurnsWithoutAResult() async throws {
        try await withHost(TestHost()) { host in
            let odd = try await host.start("noise")
            try await host.wait(odd, .finished)
            #expect(try await texts(host.transcript(odd)) == ["> noise", "cut \u{FFFD} here"])
            let quiet = try await host.start("quiet")
            try await host.wait(quiet, .finished)
        }
    }

    @Test func modeModelAndEffortChangeInARunningSession() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say Hi")
            try await host.wait(id, .finished)
            _ = try await host.client.perform(.setPermissionMode(id, .manual))
            _ = try await host.client.perform(.setModel(id, "sonnet"))
            _ = try await host.client.perform(.setEffort(id, .high))
            #expect(host.agent(id).permissionMode == .manual && host.agent(id).model == "sonnet" && host.agent(id).effort == .high)
            let requests = host.log.compactMap { $0["request"] }
            #expect(requests == [["subtype": "set_permission_mode", "mode": "default"], ["subtype": "set_model", "model": "sonnet"], ["subtype": "apply_flag_settings", "settings": ["effortLevel": "high"]]])
            await #expect(throws: HostError("Claude Code said: Model 'nope' not found")) { _ = try await host.client.perform(.setModel(id, "nope")) }
            #expect(host.agent(id).model == "sonnet")
            // Back to the default needs a new process, which the next message starts.
            _ = try await host.client.perform(.setEffort(id, nil))
            try await host.say(id, "say Again")
            try await host.wait("the next turn") { host.agent(id).outcome == "Again" }
            #expect(host.launches.count == 2 && host.launches[1].contains("--effort") == false)
        }
    }

    @Test func missingClaudeSaysWhatToDo() async throws {
        try await withHost(TestHost()) { host in
            var settings = host.engine.state.settings
            settings.claudePath = "missing"
            _ = try await host.client.perform(.saveSettings(settings))
            let id = try await host.start("say Hi")
            try await host.wait(id, .failed)
            #expect(host.agent(id).outcome?.contains("Couldn’t find Claude Code") == true)
            settings.claudePath = ""
            _ = try await host.client.perform(.saveSettings(settings))
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .finished)
            #expect(try await texts(host.transcript(id)).filter { $0 == "> say Hi" }.count == 1)
        }
    }
}
#endif
