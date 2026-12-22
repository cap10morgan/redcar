import Foundation
import RedcarModel
import Testing

@Suite struct OneLineTests {
    @Test func aQuestionLosesItsMarks() {
        let text = "**What should I do next?** For example, I could:\n\n- draft `review` comments\n* fix [the test](https://example.com)\n\n---\n## Or\n```\nx\n```"
        #expect(Agent.Request(kind: .message(text)).oneLine == "What should I do next? For example, I could: • draft review comments • fix the test Or x")
        #expect(Agent.Request(kind: .message(text)).summary == text)
    }

    @Test func otherWordsStay() {
        #expect("Rename `__init__` and snake_case_name, 2 * 3 * 4?".withoutMarkdown() == "Rename __init__ and snake_case_name, 2 * 3 * 4?")
        #expect("1. First".withoutMarkdown() == "1. First")
        #expect("abcdef".withoutMarkdown(limit: 3) == "abc…")
        #expect(Agent.Request(kind: .plan("# Do it")).oneLine == "Has a plan for you to approve")
    }

    @Test func onlyAnAgentWithoutAFolderMissesARepository() {
        func agent(_ path: String, _ kind: Agent.Request.Kind) -> Agent {
            Agent(title: "Review", reason: .person(device: nil), state: .waiting, activity: "", request: .init(kind: kind), projectPath: path)
        }
        #expect(agent("acme/tools", .start(prompt: "Review it")).missingRepository == "acme/tools")
        #expect(agent("/tmp/tools", .start(prompt: "Review it")).missingRepository == nil)
        #expect(agent("acme/tools", .plan("Do it")).missingRepository == nil)
    }
}

@Suite struct DemoTests {
    @Test func theSummaryIsDueWhenItsTriggerSays() throws {
        let status = try #require(DemoHost.sampleState().triggers.first { $0.trigger.then == .morningSummary })
        let next = Calendar.current.dateComponents([.hour, .minute, .weekday], from: try #require(status.nextCheck))
        #expect(next.hour == 8 && next.minute == 30 && (2...6).contains(next.weekday ?? 0))
    }

    @Test func aDescribedTriggerFitsAndSaysItIsMadeUp() async throws {
        guard case .draft(let draft) = try await DemoHost().perform(.draftTrigger("When a Jira ticket is mine, implement it", revising: nil)) else { Issue.record("No draft"); return }
        guard case .jira = draft.trigger.when else { Issue.record("Not about Jira"); return }
        guard case .draft(let answer) = try await DemoHost().perform(.draftTrigger("When an agent finishes a review and asks what to do next, post the findings", revising: nil)) else { Issue.record("No draft"); return }
        guard case .agent = answer.trigger.when, case .reply = answer.trigger.then else { Issue.record("Not a standing answer"); return }
        #expect(draft.notes.contains { $0.contains("demo") })
    }

    @Test func aMessageToABusyAgentWaitsAndCanBeTakenBack() async throws {
        let demo = DemoHost()
        func queued() async -> [String]? {
            for await case .state(let state) in await demo.updates() { return state.agents.first { $0.id == DemoHost.ticketAgent }?.queuedMessages }
            return nil
        }
        _ = try await demo.perform(.reply(DemoHost.ticketAgent, .text("Also the empty cart"), requestID: nil))
        #expect(await queued() == ["Also the empty cart"])
        guard case .message("Also the empty cart", _) = try await demo.perform(.unqueueMessage(DemoHost.ticketAgent, "Also the empty cart")) else { Issue.record("Words lost"); return }
        #expect(await queued() == [])
    }
}
