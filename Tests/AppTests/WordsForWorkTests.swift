@testable import Redcar
import Foundation
import RedcarModel
import Testing

@Suite struct ChangeTextTests {
    private func pieces(_ detail: String, _ tool: String) -> [String] { ChangeText.pieces(of: detail, tool: tool).map { String($0.characters) } }

    @Test func aChangeKeepsEveryLine() {
        let detail = "/tmp/cart.py\n(everywhere in the file)\n\n@@ -12,3 +12,3 @@\n a\n-b\n+\n+@@ -1,1 +1,1 @@\n@@ -40,1 +40,1 @@\n-c\n+d"
        #expect(pieces(detail, "Edit") == ["/tmp/cart.py\n(everywhere in the file)\n\nLine 12\n a\n-b\n+\n+@@ -1,1 +1,1 @@\nLine 40\n-c\n+d"])
        let added = ChangeText.pieces(of: detail, tool: "Edit").flatMap { piece in piece.runs.filter { $0.foregroundColor == .addedLines }.map { String(piece.characters[$0.range]) } }
        #expect(added == ["+\n+@@ -1,1 +1,1 @@\n", "+d"])
    }

    @Test func aCommandIsNeverReadAsAChange() {
        let command = "cat <<E\n\n@@ -1,1 +1,1 @@\nE\nrm -rf build"
        #expect(pieces(command, "Bash") == [command])
        #expect(pieces("", "Bash") == [""])
    }

    @Test func longTextsComeInPiecesAndLoseNothing() {
        let lines = (0..<10_000).map { $0 % 7 == 0 ? "" : "+line \($0)" }
        let many = pieces("/a\n\n@@ -0,0 +1,10000 @@\n" + lines.joined(separator: "\n"), "Write")
        #expect(many.joined(separator: "\n") == "/a\n\nLine 1\n" + lines.joined(separator: "\n"))
        #expect(many.allSatisfy { $0.count(where: \.isNewline) < 40 && $0.count <= 1040 })
        let line = "echo " + String(repeating: "0123456789", count: 1234)
        #expect(pieces("a\n" + line, "Bash").joined() == "a" + line)
    }
}

@Suite struct TimeAndPullRequestWordsTests {
    private let calendar = Calendar.current
    private func date(_ day: Int, _ hour: Int) throws -> Date { try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))) }
    /// "December 10" or "10 December", as the region has it.
    private func inWords(_ day: Int) throws -> String { try date(day, 0).formatted(.dateTime.month(.wide).day()) }

    @Test func soon() throws {
        let now = try date(22, 9)
        func words(_ date: Date) -> String { TimeWords.soon(date, now: now) }
        let time = try date(22, 15).formatted(date: .omitted, time: .shortened)
        #expect(words(now) == "in under a minute" && words(now.addingTimeInterval(300)) == "in 5 minutes")
        #expect(try [words(date(22, 15)), words(date(23, 15)), words(date(25, 15)), words(date(29, 15))] == ["today at \(time)", "tomorrow at \(time)", "on Friday at \(time)", "on \(inWords(29)) at \(time)"])
    }

    /// Whatever was done until the summary was written is under it.
    @Test func theSummaryNamesItsWholePeriod() throws {
        func title(since: Int, _ written: Int, now: Int) throws -> String { try MorningSummary(date: date(written, 11), since: date(since, 0), state: .ready).pastTitle(now: date(now, 12)) }
        #expect(try title(since: 21, 22, now: 22) == "Since yesterday")
        #expect(try title(since: 21, 22, now: 24) == "Since Monday")
        #expect(try title(since: 18, 21, now: 21) == "Since Friday")
        #expect(try title(since: 10, 21, now: 21) == "Since \(inWords(10))")
        #expect(try title(since: 22, 22, now: 22) == "Earlier today")
    }

    @Test func aPullRequestThatIsOverNeedsNoReview() throws {
        var pull = Agent.PullRequest(number: 7, url: try #require(URL(string: "https://example.com")), state: .open, checks: .failed, review: .changesRequested)
        #expect(AgentRowWords.pullRequest(pull) == "#7 open, checks failed, changes requested")
        pull.state = .merged
        #expect(AgentRowWords.pullRequest(pull) == "#7 merged")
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
    private func trigger(_ when: Trigger.Condition, in path: String = "") -> Trigger {
        Trigger(name: "Review", when: when, then: .startAgent(AgentPlan(prompt: "Review {{url}}", projectPath: path)))
    }
    private static let all: [Trigger.Condition] = [.jira(query: "assignee = currentUser()"), .github(query: "is:pr is:open review-requested:@me"), .agent(.init(moment: .finishes)), .schedule(.init(hour: 9, minute: 0)), .command(script: "echo", everySeconds: 300)]

    @Test(arguments: all) func noTriggerNeedsAProject(when: Trigger.Condition) {
        #expect(trigger(when).missing == nil)
    }

    @Test func theSentenceSaysWhere() {
        #expect(Self.all.map { trigger($0).sentence() } == [
            "When a Jira issue is assigned to you, start an agent in the project it’s about.",
            "When an open pull request asks for your review, start an agent in the project it’s about.",
            "When an agent finishes, start an agent in the same project.",
            "\(Trigger.Schedule(hour: 9, minute: 0).sentence), start an agent.",
            "When a script finds something new, checking every 5 minutes, start an agent in the project it’s about.",
        ])
        #expect(trigger(Self.all[0], in: "/tmp/shop").sentence().hasSuffix("start an agent in shop."))
        #expect(trigger(Self.all[3], in: "acme/tools").sentence().hasSuffix("start an agent in acme/tools."))
    }
}
