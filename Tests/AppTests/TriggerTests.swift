@testable import Redcar
import Foundation
import RedcarModel
import Testing

@Suite struct TriggerSentenceTests {
    private func github(_ query: String) -> String { Trigger.Condition.github(query: query).sentence() }
    private func asks(_ about: String?) -> String {
        Trigger(name: "", when: .agent(.init(moment: .asks, about: about)), then: .reply(text: "Percentage")).sentence()
    }

    @Test func draftsAndArchivedRepositories() {
        #expect(github("is:open is:pr draft:false archived:false review-requested:@me") == "When an open pull request that isn’t a draft asks for your review")
        #expect(github("is:pr author:@me -is:draft status:failure") == "When a pull request of yours that isn’t a draft has failing checks")
        #expect(github("is:pr -is:draft -archived:true") == "When a pull request that isn’t a draft appears")
        #expect(github("is:pr archived:true") == "When a pull request matches “archived:true”")
    }

    /// GitHub takes these for what they mean, so a list of facts would say something else.
    @Test func searchesWithOperatorsAreQuoted() {
        #expect(github("is:pr author:@me OR author:sam") == "When an issue or pull request matches “is:pr author:@me OR author:sam”")
        #expect(github("is:pr \"this OR that\"") == "When a pull request mentions “this OR that”")
        #expect(github("is:pr (author:@me OR author:sam)") == "When a pull request matches “(author:@me OR author:sam)”")
    }

    @Test func standingAnswers() {
        #expect(asks("whether a discount should be a percentage or a fixed amount") == "When an agent asks whether a discount should be a percentage or a fixed amount, answer “Percentage”.")
        #expect(asks("What to do after a review.") == "When an agent asks what to do after a review, answer “Percentage”.")
        #expect(asks("GitHub labels") == "When an agent asks GitHub labels, answer “Percentage”.")
        #expect(asks("Which one?") == "When an agent asks “Which one?”, answer “Percentage”.")
        #expect(asks(" ") == "When an agent asks something, answer “Percentage”.")
    }

    @Test func whoGetsAPullRequestIsSaid() {
        func sentence(_ when: Trigger.Condition, asksFirst: Bool = false) -> String {
            Trigger(name: "", when: when, then: .startAgent(AgentPlan(prompt: "Fix it", projectPath: "", asksFirst: asksFirst, goesToAuthor: true))).sentence()
        }
        let failing = Trigger.Condition.github(query: "is:pr is:open author:@me status:failure")
        #expect(sentence(failing) == "When an open pull request of yours has failing checks, tell the agent that made it, or start one in the project it’s about if there is none.")
        #expect(sentence(failing, asksFirst: true).hasSuffix("ask you, then start an agent in the project it’s about."))
        // Left over from another kind of event.
        #expect(sentence(.jira(query: "a = b")).hasSuffix("start an agent in the project it’s about."))
    }

    @Test func aFullStopIsNeverDoubled() {
        let trigger = Trigger(name: "", when: .agent(.init(moment: .fails)), then: .notify(text: "It failed."))
        #expect(trigger.sentence() == "When an agent fails, tell you “It failed.”")
    }
}

@Suite struct ScriptPreviewTests {
    @Test func onlyAScriptThatIsOnCanBeTried() {
        func state(isOn: Bool) -> HostState {
            let trigger = Trigger(id: id, name: "", isOn: isOn, when: .command(script: "echo a", everySeconds: 60), then: .notify(text: "t"))
            return HostState(host: HostInfo(id: UUID(), name: "Studio", appVersion: "1"), triggers: [TriggerStatus(trigger: trigger)])
        }
        let id = UUID()
        #expect(state(isOn: true).runs("echo a", for: id))
        #expect(!state(isOn: true).runs("echo b", for: id))
        #expect(!state(isOn: true).runs("echo a", for: UUID()))
        #expect(!state(isOn: false).runs("echo a", for: id))
    }
}

/// Answers a request to write a trigger only when told to.
private actor SlowWriter: HostClient {
    private var waiting: CheckedContinuation<HostResult, any Error>?
    var isAsked: Bool { waiting != nil }
    func updates() -> AsyncStream<HostUpdate> { AsyncStream { _ in } }
    func perform(_ command: HostCommand) async throws -> HostResult { try await withCheckedThrowingContinuation { waiting = $0 } }
    func finish(_ result: Result<HostResult, any Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }
}

@Suite @MainActor struct TriggerDescriptionTests {
    private let writer = SlowWriter()
    private let written = TriggerDraft(trigger: Trigger(name: "Checks", when: .github(query: "is:pr"), then: .notify(text: "t")))

    private func start(_ description: TriggerDescription) async -> HostModel {
        let host = HostModel(info: HostInfo(id: UUID(), name: "Studio", appVersion: "1"), isLocal: true, client: writer)
        description.text = "Tell me when checks fail"
        description.write(on: host)
        while await !writer.isAsked { await Task.yield() }
        return host
    }

    private func settle(_ description: TriggerDescription) async { while description.isWriting { await Task.yield() } }

    @Test func aDraftWaitsUntilItIsTaken() async {
        let shell = ShellModel()
        let host = HostModel(info: HostInfo(id: UUID(), name: "Studio", appVersion: "1"), isLocal: true, client: writer)
        let description = shell.description(for: host)
        _ = await start(description)
        await writer.finish(.success(.draft(written)))
        await settle(description)
        #expect(shell.description(for: host) === description)
        #expect(description.text == "Tell me when checks fail")
        #expect(description.takeDraft() == written)
        #expect(description.takeDraft() == nil && description.text.isEmpty)
    }

    @Test func aFailureOrCancellingKeepsTheSentence() async {
        let description = TriggerDescription()
        _ = await start(description)
        await writer.finish(.failure(HostError("No.")))
        await settle(description)
        #expect(description.problem == "No." && description.draft == nil && !description.text.isEmpty)

        _ = await start(description)
        description.cancel()
        #expect(!description.isWriting && description.problem == nil)
        await writer.finish(.success(.draft(written)))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(description.draft == nil && !description.text.isEmpty)
    }
}
