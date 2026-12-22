@testable import Redcar
import Foundation
import RedcarModel
import Testing

private let words = "The connection to Studio was lost before it answered."

/// Loses the answer to the first command that does something. What `outcome` does is what the host says about it later.
private func losing(_ agents: [Agent] = [], said: [TranscriptItem] = [], outcome: @escaping @Sendable () async throws -> HostResult) -> ScriptedHost {
    ScriptedHost(agents) { command in
        switch command {
        case .openTranscript: .transcript(said)
        case .closeTranscript, .loadShipPlan: nil
        default: throw UnconfirmedError(words, outcome: outcome)
        }
    }
}

private func forgotten() async throws -> HostResult { throw UnconfirmedError(words) { .done } }
private func said(_ text: String, at date: Date = .now) -> TranscriptItem { .init(date: date, kind: .user(text: text, answeredBy: nil, imageCount: 0)) }

@MainActor @Suite struct UnconfirmedMessageTests {
    private func write(_ text: String, to agent: Agent, on host: HostModel) -> MessageModel {
        let message = host.message(to: agent.id)
        message.isOnScreen = true
        message.draft.text = text
        return message
    }

    @Test func itIsKeptAsideUntilTheHostSaysThatItArrived() async {
        let agent = testAgent(), gate = Gate(), host = await connected(losing([agent]) { await gate.wait(); return .done })
        let message = write("Hello", to: agent, on: host), sending = message.send(answering: nil, on: host)
        #expect(await eventually { message.unconfirmed.map(\.draft.text) == ["Hello"] })
        #expect(message.draft.isEmpty && !message.isSending && message.problem == nil && host.problem == nil)
        // Also if Redcar is closed now.
        #expect(DraftStorage.standard.loadUnconfirmed(host: host.id, agent: agent.id).map(\.draft.text) == ["Hello"])
        #expect(DraftStorage.standard.load(host: host.id, agent: agent.id).isEmpty)
        await gate.open()
        await sending?.value
        #expect(message.unconfirmed.isEmpty && message.draft.isEmpty)
        #expect(DraftStorage.standard.loadUnconfirmed(host: host.id, agent: agent.id).isEmpty)
    }

    @Test func itComesBackWhenTheHostSaysThatItDidNot() async {
        let agent = testAgent(), host = await connected(losing([agent]) { throw HostError("Write a message first.") })
        let message = write("Hello", to: agent, on: host)
        await message.send(answering: nil, on: host)?.value
        #expect(message.unconfirmed.isEmpty && message.draft.text == "Hello" && message.problem == "Write a message first.")
    }

    @Test(arguments: [("Hello", Date.now, true), ("Hello there", .now, false), ("Hello", .now.addingTimeInterval(-3600), false)])
    func whenNobodyKnowsTheConversationIsLookedAt(there: String, at date: Date, isIt: Bool) async {
        let agent = testAgent(), host = await connected(losing([agent], said: [said(there, at: date)], outcome: forgotten))
        let message = write("Hello", to: agent, on: host)
        await message.send(answering: nil, on: host)?.value
        #expect(message.draft.isEmpty)
        #expect(message.unconfirmed.map(\.needsDecision) == (isIt ? [] : [true]))
        guard let one = message.unconfirmed.first else { return }
        message.draft.text = "And"
        message.putBack(one)
        #expect(message.draft.text == "And\nHello" && message.unconfirmed.isEmpty)
    }

    @Test func theQueueIsLookedAtTooAndAnOlderMessageIsNotTakenForIt() async {
        var agent = testAgent(.working)
        agent.queuedMessages = ["yes"]
        let client = losing([agent], outcome: forgotten), host = await connected(client), message = write("yes", to: agent, on: host)
        await message.send(answering: nil, on: host)?.value
        #expect(message.unconfirmed.map(\.needsDecision) == [true])
        message.unconfirmed.first.map { message.discard($0.id) }

        message.draft.text = "Also the docs"
        let gate = Gate()
        await client.change { command in
            if case .reply = command { throw UnconfirmedError(words) { await gate.wait(); throw UnconfirmedError(words) { .done } } }
            return if case .openTranscript = command { .transcript([]) } else { nil }
        }
        let sending = message.send(answering: nil, on: host)
        await eventually { !message.unconfirmed.isEmpty }
        agent.queuedMessages = ["yes", "Also the docs"]
        await client.send(.agent(agent))
        await gate.open()
        await sending?.value
        #expect(message.unconfirmed.isEmpty && message.draft.isEmpty)
    }

    @Test func afterRedcarWasClosedItIsLookedForAgain() async {
        let here = testAgent(), gone = testAgent(), client = losing([here, gone], said: [said("Hello")], outcome: forgotten)
        for (agent, text) in [(here, "Hello"), (gone, "Bye")] {
            DraftStorage.standard.save([Unconfirmed(draft: AgentDraft(text: text))], host: client.info.id, agent: agent.id)
        }
        let host = await connected(client)
        #expect(await eventually { host.message(to: here.id).unconfirmed.isEmpty })
        #expect(await eventually { host.message(to: gone.id).unconfirmed.first?.needsDecision == true })
    }
}

@MainActor @Suite struct UnconfirmedAnswerTests {
    @Test func itCountsAsBeingSentUntilTheHostSaysMore() async throws {
        var agent = testAgent(.waiting, .message("Which one?"))
        let gate = Gate(), client = losing([agent]) { await gate.wait(); return .done }
        let host = await connected(client), request = try #require(agent.request), answer = host.answer(to: request, of: agent.id)
        answer.words = "Green"
        let sending = Task { try await answer.sendNow(.text("Green"), on: host) }
        #expect(await eventually { answer.isUnsure })
        #expect(answer.isSending && answer.problem == nil)
        agent.request = nil
        await client.send(.agent(agent))
        await eventually { host.agent(agent.id)?.request == nil }
        #expect(host.leftovers.isEmpty)
        await gate.open()
        try await sending.value
        #expect(!answer.isUnsure && answer.typed == nil && host.leftovers.isEmpty && host.problem == nil)
        #expect(host.message(to: agent.id).draft.isEmpty)
    }

    @Test func aQuestionThatIsStillOpenHasNoAnswerYet() async throws {
        let agent = testAgent(.waiting, .message("Which one?")), host = await connected(losing([agent], outcome: forgotten))
        let answer = host.answer(to: try #require(agent.request), of: agent.id)
        answer.words = "Green"
        await #expect(throws: HostError.self) { try await answer.sendNow(.text("Green"), on: host) }
        #expect(answer.words == "Green" && !answer.isSending)
    }

    @Test(arguments: [true, false]) func aQuestionThatIsGoneLeavesTheWordsAside(wasSaid: Bool) async throws {
        var agent = testAgent(.waiting, .message("Which one?"))
        let gate = Gate(), client = losing([agent], said: wasSaid ? [said("Green")] : []) { await gate.wait(); return try await forgotten() }
        let host = await connected(client), answer = host.answer(to: try #require(agent.request), of: agent.id)
        answer.words = "Green"
        let sending = Task { try await answer.sendNow(.text("Green"), on: host) }
        await eventually { answer.isUnsure }
        agent.request = nil
        await client.send(.agent(agent))
        await gate.open()
        try await sending.value
        #expect(host.message(to: agent.id).draft.isEmpty)
        #expect(host.message(to: agent.id).unconfirmed.map(\.draft.text) == (wasSaid ? [] : ["Green"]))
        #expect(host.leftovers[agent.id] == (wasSaid ? nil : .init(words: "Green", isUnconfirmed: true)))
    }
}

@MainActor @Suite struct UnconfirmedCommandTests {
    private let plan = AgentPlan(prompt: "Fix the cart", projectPath: "/tmp/shop")

    @Test func aButtonNeverClaimsThatNothingHappened() async {
        let agent = testAgent(), host = await connected(losing([agent], outcome: forgotten))
        #expect(await host.attempt(.stop(agent.id)) == nil)
        #expect(host.isInDoubt && host.problem != nil)
        host.problem = "Something else"
        #expect(!host.isInDoubt)
        let sure = await connected(losing([agent]) { .done })
        #expect(await sure.attempt(.stop(agent.id)) == .done)
        #expect(sure.problem == nil)
    }

    @Test func anAgentThatMayHaveStartedIsNotOfferedAgain() async throws {
        let gate = Gate(), id = UUID(), host = await connected(losing { await gate.wait(); return .agent(id) }), shell = ShellModel()
        shell.newAgentPrompt = "Fix the cart"
        let starting = Task { try await shell.startAgent(plan, on: host) }
        #expect(await eventually { shell.unconfirmedStarts.map(\.draft.text) == ["Fix the cart"] })
        #expect(shell.newAgentPrompt.isEmpty)
        await gate.open()
        #expect(try await starting.value == id)
        #expect(shell.unconfirmedStarts.isEmpty && shell.newAgentPrompt.isEmpty)
    }

    @Test func whatDidNotStartIsPutBack() async throws {
        let host = await connected(losing { throw HostError("No such folder.") }), shell = ShellModel()
        shell.newAgentPrompt = "Fix the cart"
        await #expect(throws: HostError.self) { try await shell.startAgent(plan, on: host) }
        #expect(shell.newAgentPrompt == "Fix the cart" && shell.unconfirmedStarts.isEmpty)
    }

    @Test(arguments: ["Fix the cart", "Something else"]) func whenNobodyKnowsNewAgentsAreLookedAt(prompt: String) async throws {
        let agent = testAgent(.working), host = await connected(losing([agent], said: [said(prompt)], outcome: forgotten)), shell = ShellModel()
        shell.newAgentPrompt = "Fix the cart"
        let id = try await shell.startAgent(plan, on: host)
        #expect(id == (prompt == "Fix the cart" ? agent.id : nil))
        #expect(shell.unconfirmedStarts.map(\.needsDecision) == (id == nil ? [true] : []))
    }
}
