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

    @Test func standingAnswers() {
        #expect(asks("whether a discount should be a percentage or a fixed amount") == "When an agent asks whether a discount should be a percentage or a fixed amount, answer “Percentage”.")
        #expect(asks("What to do after a review.") == "When an agent asks what to do after a review, answer “Percentage”.")
        #expect(asks("GitHub labels") == "When an agent asks GitHub labels, answer “Percentage”.")
        #expect(asks("Which one?") == "When an agent asks “Which one?”, answer “Percentage”.")
        #expect(asks(" ") == "When an agent asks something, answer “Percentage”.")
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
