@testable import Redcar
import Foundation
import RedcarModel
import Testing

private func text(_ colored: AttributedString) -> String { String(colored.characters) }

@Suite struct ChangeTextTests {
    @Test func aChangeKeepsEveryLine() {
        let detail = "/tmp/cart.py\n(everywhere in the file)\n\n@@ -12,3 +12,3 @@\n a\n-b\n+\n+@@ -1,1 +1,1 @@\n@@ -40,1 +40,1 @@\n-c\n+d"
        #expect(text(ChangeText.colored(detail, tool: "Edit")) == "/tmp/cart.py\n(everywhere in the file)\n\nLine 12\n a\n-b\n+\n+@@ -1,1 +1,1 @@\nLine 40\n-c\n+d")
    }

    @Test func aCommandIsNeverReadAsAChange() {
        let command = "cat <<E\n\n@@ -1,1 +1,1 @@\nE\nrm -rf build"
        #expect(text(ChangeText.colored(command, tool: "Bash")) == command)
    }
}

@Suite struct RecentDestinationTests {
    private let agent = Agent(title: "Fix the cart", reason: .person(device: nil), state: .working, activity: "Reading", projectPath: "/tmp/p")
    private let trigger = TriggerStatus(trigger: Trigger(name: "Checks", when: .github(query: "is:pr"), then: .notify(text: "Failed")))
    private let page = URL(string: "https://github.com/example/shop/pull/7")!

    private func destination(_ activity: Activity) -> OverviewWords.Destination? {
        OverviewWords.destination(activity, in: HostState(host: HostInfo(id: UUID(), name: "Studio", appVersion: "1.0"), agents: [agent], triggers: [trigger]))
    }

    @Test func eachRowOpensWhatItIsAbout() {
        #expect(destination(.init(kind: .fired, text: "", agentID: agent.id, triggerID: trigger.id, url: page)) == .agent(agent.id))
        #expect(destination(.init(kind: .fired, text: "", triggerID: trigger.id, url: page)) == .page(page))
        #expect(destination(.init(kind: .fired, text: "", triggerID: trigger.id)) == .trigger(trigger.id))
        #expect(destination(.init(kind: .summary, text: "")) == .morning)
        #expect(destination(.init(kind: .finished, text: "", agentID: UUID())) == nil)
    }

    @Test func onlyWebPagesOpen() {
        #expect(destination(.init(kind: .fired, text: "", url: URL(string: "file:///Applications")!)) == nil)
    }
}

@Suite struct OwnProjectTests {
    private func trigger(_ when: Trigger.Condition) -> Trigger {
        Trigger(name: "Review", when: when, then: .startAgent(AgentPlan(prompt: "Review {{url}}", projectPath: "")))
    }

    @Test func onlyGitHubFindsTheProject() {
        #expect(trigger(.github(query: "is:pr is:open review-requested:@me")).missing == nil)
        #expect(trigger(.jira(query: "assignee = currentUser()")).missing != nil)
    }

    @Test func theSentenceSaysWhere() {
        #expect(trigger(.github(query: "is:pr is:open review-requested:@me")).sentence() == "When an open pull request asks for your review, start an agent in its project.")
    }
}
