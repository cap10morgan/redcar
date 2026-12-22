@testable import Redcar
import Foundation
import RedcarModel
import Testing

private func entry(_ id: String) -> TranscriptItem { .init(id: id, date: .distantPast, kind: .assistant(text: id)) }

@MainActor @Suite struct AgentTranscriptLoadingTests {
    /// Opened while still connecting: the state that arrives loads it a second time.
    @Test func overlappingLoadsLoseNothing() async {
        let agent = testAgent(.working), client = ScriptedHost([agent]), host = await connected(client)
        // Each answer is what the host had when it was asked.
        let first = Gate(), second = Gate()
        await client.change { command in
            guard case .openTranscript = command else { return nil }
            if await client.commands.count == 1 { await first.wait() } else { await second.wait() }
            return .transcript([entry("one")])
        }
        let opening = Task { await host.openTranscript(agent.id) }
        await eventually { await client.commands.count == 1 }
        await client.send(.state(host.state))
        await eventually { await client.commands.count == 2 }
        await client.send(.transcript(agent.id, [entry("two")]))
        await eventually { host.transcripts[agent.id]?.map(\.id) == ["two"] }
        await first.open()
        await opening.value
        #expect(host.transcripts[agent.id]?.map(\.id) == ["one", "two"])
        await client.send(.transcript(agent.id, [entry("three")]))
        await eventually { host.transcripts[agent.id]?.last?.id == "three" }
        await second.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(host.transcripts[agent.id]?.map(\.id) == ["one", "two", "three"])
    }
}

/// Holds something up until the test lets it go.
actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
}

private struct Refused: Error, LocalizedError { var errorDescription: String? { "Not connected to Studio." } }

@MainActor @Suite struct AgentTranscriptProblemTests {
    @Test func aFailureIsNotAnEmptyConversation() async {
        let agent = testAgent(), client = ScriptedHost([agent]), host = await connected(client)
        await client.change { if case .openTranscript = $0 { throw Refused() } else { nil } }
        await host.openTranscript(agent.id)
        #expect(host.transcriptProblems[agent.id] == "Not connected to Studio.")
        #expect(host.transcripts[agent.id] == nil)
        #expect(host.problem == nil)
        await client.change { if case .openTranscript = $0 { .transcript([]) } else { nil } }
        await host.loadTranscript(agent.id)
        #expect(host.transcriptProblems[agent.id] == nil)
        #expect(host.transcripts[agent.id] == [])
    }
}

@MainActor @Suite struct AgentWritingTests {
    private let comment = AgentDraft.Comment(path: "a.swift", line: 1, isRemoved: false, code: "let a", text: "Why?")

    @Test func aMessageThatFailsComesBackBeforeWhatWasTypedSince() async {
        let agent = testAgent(), gate = Gate(), client = ScriptedHost([agent]) { _ in await gate.wait(); throw Refused() }
        let host = await connected(client), message = host.message(to: agent.id)
        message.isOnScreen = true
        let written = AgentDraft(text: "A long message", images: [.init(data: Data([1]))], comments: [comment])
        message.draft = written
        let sending = message.send(answering: nil, on: host)
        #expect(message.draft.isEmpty)
        message.draft.text = "And"
        await gate.open()
        await sending?.value
        #expect(message.draft == AgentDraft(text: "A long message\nAnd", images: written.images, comments: [comment]))
        #expect(message.problem == "Not connected to Studio.")
        #expect(host.problem == nil)
    }

    @Test func aMessageIsKeptUntilItHasArrived() async {
        let agent = testAgent(), gate = Gate(), client = ScriptedHost([agent]) { _ in await gate.wait(); return nil }
        let host = await connected(client), message = host.message(to: agent.id)
        func saved() -> String { DraftStorage.standard.load(host: host.id, agent: agent.id).text }
        message.draft.text = "Hello"
        let sending = message.send(answering: nil, on: host)
        message.save()
        #expect(saved() == "Hello")
        await gate.open()
        await sending?.value
        #expect(saved() == "")
        #expect(message.draft.isEmpty)
    }

    @Test func aFailureElsewhereIsAnnounced() async {
        let agent = testAgent(), client = ScriptedHost([agent]) { _ in throw Refused() }
        let host = await connected(client), message = host.message(to: agent.id)
        message.draft.text = "Hello"
        await message.send(answering: nil, on: host)?.value
        #expect(host.problem?.contains("Fix the cart") == true)
        #expect(host.message(to: agent.id).draft.text == "Hello")
    }

    @Test func anUnfinishedCommentIsNotSent() async {
        let agent = testAgent(), client = ScriptedHost([agent]), host = await connected(client), message = host.message(to: agent.id)
        message.draft = AgentDraft(text: "Hello", unfinished: comment)
        await message.send(answering: nil, on: host)?.value
        #expect(await client.commands == [.reply(agent.id, .text("Hello"), requestID: nil)])
        #expect(message.draft == AgentDraft(unfinished: comment))
        message.save()
        #expect(DraftStorage.standard.load(host: host.id, agent: agent.id).unfinished == comment)
    }

    @Test func aQueuedMessageComesBackOnlyIfTheHostLetsGo() async {
        let agent = testAgent(.working), client = ScriptedHost([agent]) { _ in throw Refused() }
        let host = await connected(client)
        #expect(await !host.takeBack("Also the docs", from: agent.id))
        #expect(host.message(to: agent.id).draft.isEmpty)
        #expect(host.problem != nil)
        await client.change { _ in .message("Also the docs", images: [Data([1])]) }
        #expect(await host.takeBack("Also the docs", from: agent.id))
        #expect(host.message(to: agent.id).draft.text == "Also the docs")
        #expect(host.message(to: agent.id).draft.images.map(\.data) == [Data([1])])
        // By now it exists nowhere else.
        #expect(DraftStorage.standard.load(host: host.id, agent: agent.id).text == "Also the docs")
    }
}

@MainActor @Suite struct AgentAnswerTests {
    private let question = Agent.Question(text: "Which one?", options: [.init(label: "Red"), .init(label: "Blue")])

    @Test func wordsStayWithAnOpenRequestAndMoveOnWhenItGoes() async throws {
        var agent = testAgent(.waiting, .questions([question]))
        let client = ScriptedHost([agent]), host = await connected(client), request = try #require(agent.request)
        host.answer(to: request, of: agent.id).choices.write("Green", for: question)
        // Another card, or the same one after a change of screen or a reconnect.
        agent.updatedAt = .distantFuture
        await client.send(.agent(agent))
        await client.send(.state(host.state))
        await eventually { host.agent(agent.id)?.updatedAt == .distantFuture }
        #expect(host.answer(to: request, of: agent.id).typed == "Green")
        #expect(host.leftovers.isEmpty)

        agent.request = nil
        agent.state = .working
        await client.send(.agent(agent))
        await eventually { host.leftovers[agent.id] != nil }
        #expect(host.leftovers[agent.id]?.words == "Green")
        #expect(host.message(to: agent.id).draft.text == "Green")
    }

    /// The agent's news can come before the answer to the command, most of all from another Mac.
    @Test(arguments: [false, true]) func aSentAnswerIsNotALeftover(fromSheet: Bool) async throws {
        var agent = testAgent(.waiting, .questions([question]))
        let gate = Gate(), client = ScriptedHost([agent]) { _ in await gate.wait(); return nil }
        let host = await connected(client), request = try #require(agent.request), answer = host.answer(to: request, of: agent.id)
        answer.choices.write("Green", for: question)
        let reply = Reply.answers(["Which one?": ["Green"]])
        if fromSheet { Task { try? await answer.sendNow(reply, on: host) } } else { answer.send(reply, on: host) }
        await eventually { await client.commands.count == 1 }
        agent.request = nil
        await client.send(.agent(agent))
        await eventually { host.agent(agent.id)?.request == nil }
        await gate.open()
        await eventually { answer.typed == nil }
        #expect(answer.typed == nil)
        #expect(host.leftovers.isEmpty)
        #expect(host.message(to: agent.id).draft.isEmpty)
    }

    @Test func anAnswerThatFailsInTheSheetIsKept() async throws {
        var agent = testAgent(.waiting, .message("Which one?"))
        let gate = Gate(), client = ScriptedHost([agent]) { _ in await gate.wait(); throw Refused() }
        let host = await connected(client), request = try #require(agent.request), answer = host.answer(to: request, of: agent.id)
        answer.words = "Green"
        let sending = Task { try await answer.sendNow(.text("Green"), on: host) }
        await eventually { answer.isSending }
        agent.request = nil
        await client.send(.agent(agent))
        await eventually { host.agent(agent.id)?.request == nil }
        await gate.open()
        await #expect(throws: Refused.self) { try await sending.value }
        #expect(host.message(to: agent.id).draft.text == "Green")
    }

    @Test func anAnswerThatFailsWithNobodyLookingIsKeptAndAnnounced() async throws {
        let agent = testAgent(.waiting, .message("Which one?"))
        let client = ScriptedHost([agent]) { _ in throw Refused() }
        let host = await connected(client), request = try #require(agent.request), answer = host.answer(to: request, of: agent.id)
        answer.words = "Green"
        await answer.send(.text("Green"), on: host)?.value
        #expect(host.answer(to: request, of: agent.id).words == "Green")
        #expect(host.problem?.contains("wasn’t sent") == true)
    }

    @Test func anAnswerThatFailsAfterItsRequestWentIsKept() async throws {
        var agent = testAgent(.waiting, .message("Which one?"))
        let gate = Gate(), client = ScriptedHost([agent]) { _ in await gate.wait(); throw Refused() }
        let host = await connected(client), request = try #require(agent.request), answer = host.answer(to: request, of: agent.id)
        answer.words = "Green"
        let sending = answer.send(.text("Green"), on: host)
        agent.request = .init(kind: .message("Something else?"))
        await client.send(.agent(agent))
        await eventually { host.agent(agent.id)?.request?.id != request.id }
        await gate.open()
        await sending?.value
        #expect(host.message(to: agent.id).draft.text == "Green")
        #expect(host.problem != nil)
    }
}

@MainActor @Suite struct AgentRemovalTests {
    @Test func aWorkingAgentIsStoppedFirst() async {
        var agent = testAgent(.working)
        let client = ScriptedHost([agent]), host = await connected(client), id = agent.id
        let removing = Task { await host.remove(id, deletingWorktree: false) }
        await eventually { await client.commands == [.stop(id)] }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await client.commands == [.stop(id)])
        agent.state = .stopped
        await client.send(.agent(agent))
        #expect(await removing.value)
        #expect(await client.commands == [.stop(id), .remove(id, deletingWorktree: false)])
    }

    @Test func onlyAWorkingAgentNeedsStopping() async {
        let agent = testAgent(.waiting, .message("Which one?")), client = ScriptedHost([agent]), host = await connected(client)
        #expect(await host.remove(agent.id, deletingWorktree: true))
        #expect(await client.commands == [.remove(agent.id, deletingWorktree: true)])
    }

    @Test(arguments: [(Agent.State.finished, true), (.stopped, true), (.failed, true), (.working, false), (.waiting, false), (.queued, false)])
    func aConversationContinuesElsewhereOnlyWhenItRests(_ state: Agent.State, _ can: Bool) {
        var agent = testAgent(state)
        #expect(!agent.canContinueElsewhere)
        agent.claudeSession = "s"
        #expect(agent.canContinueElsewhere == can)
    }
}
