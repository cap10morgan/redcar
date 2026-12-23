#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

@Suite struct SummaryTests {
    private static let start = "2026-12-18 00:00" // Friday
    private static let nowText = "2026-12-21 08:30" // Monday

    private func collector(github: Bool = true, jira: Bool = true) throws -> SummaryCollector {
        let work = try fixture("github-work.json"), moved = try fixture("jira-moved.json"), open = try fixture("jira-open.json")
        let gh = GitHubClient { arguments, _ in
            guard github else { return .printed("", error: "gh auth login", status: 4) }
            return .printed(arguments.contains("user") ? "me\n" : work)
        }
        let http = StubHTTP { request in
            guard request.url?.lastPathComponent != "myself" else { return .init(body: #"{"accountId":"me1","displayName":"Test User"}"#) }
            return .init(body: String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("CHANGED") ? moved : open)
        }
        return SummaryCollector(github: gh, jira: JiraClient(http: http, secrets: jira ? try .signedIn() : StubSecrets()))
    }

    private func facts(agents: [Agent] = [], recent: [Activity] = [], since: String = start, now: String = nowText, collector: SummaryCollector? = nil) async throws -> SummaryFacts {
        let collector = try collector ?? self.collector()
        let sources = await collector.collect(from: try moment("2026-12-07 00:00"), reviewSearch: "review-requested:@me")
        return SummaryFacts(sources, agents: agents, recent: recent, since: try moment(since), now: try moment(now), calendar: losAngeles)
    }

    private func agent(_ title: String, _ state: Agent.State, updated: String = "2026-12-19 10:00", request: Agent.Request? = nil, outcome: String? = nil, url: String? = nil, unread: Bool = false) throws -> Agent {
        Agent(title: title, reason: .person(device: nil), state: state, activity: "Doing it", request: request, outcome: outcome, projectPath: "/p", updatedAt: try moment(updated), isUnread: unread,
              pullRequest: url.flatMap(URL.init(string:)).map { .init(number: 1, url: $0, state: .open) })
    }

    // MARK: Facts

    @Test func sortsWhatItFound() async throws {
        let facts = try await facts()
        #expect(facts.done.map(\.id) == ["ABC-1", "acme/web#7"])
        #expect(facts.done.map(\.status) == ["moved ticket from In Progress to Done on Friday", "merged my pull request on Friday"])
        #expect(facts.inProgress.map(\.status) == ["my ticket is In Progress"])
        #expect(facts.blocked.map(\.status) == ["my ticket is In Progress, blocked by OPS-9 (To Do)", "my ticket is Blocked"])
        #expect(facts.needsYou.map(\.status) == [
            "sam’s pull request is waiting for my review, opened on Friday",
            "my pull request has changes requested by kim; failing checks: ci/build, unit tests; merge conflicts",
            "my pull request is approved and ready to merge",
        ])
        #expect(facts.gaps.isEmpty)
        #expect(facts.needsYou[0].url?.absoluteString == "https://github.com/acme/web/pull/9")
    }

    @Test func includesAgents() async throws {
        let agents = [
            try agent("Export page", .waiting, request: .init(kind: .message("Which format?"))),
            try agent("Settings", .finished, outcome: "All\ndone."),
            try agent("Old", .finished, updated: "2026-12-01 10:00"),
            try agent("Search", .failed, unread: true),
            try agent("Docs", .working),
            try agent("Login", .finished, url: "https://github.com/acme/web/pull/7"),
        ]
        let removed = Activity(date: try moment("2026-12-19 11:00"), kind: .finished, text: "Tidied the footer", agentID: UUID())
        let facts = try await facts(agents: agents, recent: [removed])
        #expect(facts.needsYou.first?.status == "an agent is waiting for my answer: Which format?")
        #expect(facts.needsYou.first?.agentID == agents[0].id)
        #expect(facts.needsYou.last?.title == "Search")
        // The login agent's pull request is already there as itself.
        #expect(facts.done.compactMap { $0.id.hasPrefix("agent") ? $0.title : nil } == ["Tidied the footer", "Settings"])
        #expect(facts.done.first { $0.title == "Settings" }?.status == "an agent finished this: All done. on Saturday")
        #expect(facts.inProgress.map(\.title) == ["Export page", "Docs"])
    }

    @Test func aRemovedAgentIsListedOnce() async throws {
        let gone = UUID()
        func finished(_ time: String, _ title: String, _ id: UUID?) throws -> Activity { Activity(date: try moment(time), kind: .finished, text: title + " finished", agentID: id) }
        let recent = try [
            finished("2026-12-19 11:00", "Add vouchers", gone), finished("2026-12-20 11:00", "Add vouchers to the cart", gone),
            finished("2026-12-20 10:00", "Tidy the footer", UUID()),
        ]
        #expect(try await facts(recent: recent).done.compactMap { $0.id.hasPrefix("agent") ? $0.title : nil } == ["Add vouchers to the cart", "Tidy the footer"])
    }

    @Test func goesBackFurtherAfterTimeOff() async throws {
        let facts = try await facts(since: "2026-12-29 00:00", now: "2026-12-30 08:30")
        #expect(facts.since == (try moment("2026-12-18 00:00")))
        #expect(facts.done.count == 2)
    }

    // MARK: What happened when

    private func pullRequest(_ more: String) -> String {
        #"{"number":4,"title":"Export","url":"https://github.com/acme/web/pull/4","isDraft":false,"createdAt":"2026-12-01T17:00:00Z","author":{"login":"kim"},"repository":{"nameWithOwner":"acme/web"},\#(more)}"#
    }

    private func work(merged: String = "", reviewed: String = "", mine: String = "", errors: String = "") -> String {
        func search(_ nodes: String) -> String { #"{"issueCount":\#(nodes.isEmpty ? 0 : 1),"nodes":[\#(nodes)]}"# }
        return #"{"data":{"merged":\#(search(merged)),"opened":\#(search("")),"reviewed":\#(search(reviewed)),"awaiting":\#(search("")),"mine":\#(search(mine))}\#(errors)}"#
    }

    private func gitHub(_ answers: String...) -> SummaryCollector {
        let left = Mutex(answers)
        let client = GitHubClient { arguments, _ in
            .printed(arguments.contains("user") ? "me" : left.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] })
        }
        return SummaryCollector(github: client, jira: JiraClient(http: StubHTTP { _ in .init() }, secrets: StubSecrets()), pauses: (.zero, .zero))
    }

    @Test func aReviewIsWhatItEndedUpAs() async throws {
        func reviews(_ list: (String, String)...) -> String {
            pullRequest(#""reviews":{"nodes":[\#(list.map { #"{"state":"\#($0.0)","submittedAt":"\#($0.1)T18:00:00Z"}"# }.joined(separator: ","))]}"#)
        }
        func said(_ review: String) async throws -> [String] {
            try await facts(since: "2026-12-21 00:00", now: "2026-12-22 08:30", collector: gitHub(work(reviewed: review))).done.map(\.status)
        }
        #expect(try await said(reviews(("CHANGES_REQUESTED", "2026-12-14"), ("APPROVED", "2026-12-21"))) == ["approved kim’s pull request yesterday"])
        #expect(try await said(reviews(("CHANGES_REQUESTED", "2026-12-14"), ("COMMENTED", "2026-12-21"))) == ["commented on kim’s pull request yesterday"])
        #expect(try await said(reviews(("APPROVED", "2026-12-21"), ("COMMENTED", "2026-12-21"))) == ["approved kim’s pull request yesterday"])
    }

    @Test func onlyMovesInThePeriodCount() async throws {
        func issue(_ key: String, _ moves: (String, String, String)...) -> String {
            let histories = moves.map { #"{"created":"\#($0.0)T10:00:00.000-0800","author":{"accountId":"me1"},"items":[{"field":"status","fromString":"\#($0.1)","toString":"\#($0.2)"}]}"# }
            return #"{"key":"\#(key)","fields":{"summary":"T"},"changelog":{"histories":[\#(histories.joined(separator: ","))]}}"#
        }
        let moved = #"{"isLast":true,"issues":[\#(issue("SHOP-1", ("2026-10-02", "Backlog", "In Progress"), ("2026-12-21", "In Review", "Done"))),\#(issue("SHOP-2", ("2026-10-02", "To Do", "In Progress"), ("2026-12-21", "In Progress", "To Do")))]}"#
        let http = StubHTTP { request in
            guard request.url?.lastPathComponent != "myself" else { return .init(body: #"{"accountId":"me1","displayName":"Test User"}"#) }
            return .init(body: String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("CHANGED") ? moved : #"{"issues":[],"isLast":true}"#)
        }
        let collector = SummaryCollector(github: GitHubClient { _, _ in .printed("", error: "gh auth login", status: 4) }, jira: JiraClient(http: http, secrets: try StubSecrets.signedIn()))
        let done = try await facts(since: "2026-12-21 00:00", now: "2026-12-22 08:30", collector: collector).done
        #expect(Set(done.map { "\($0.id) \($0.status)" }) == ["SHOP-1 moved ticket from In Review to Done yesterday", "SHOP-2 moved ticket from In Progress to To Do yesterday"])
    }

    @Test func whatTriggersHadAgentsDoIsNotMyLastWorkingDay() async throws {
        let merged = pullRequest(#""mergedAt":"2026-12-16T20:00:00Z""#)
        var agent = try agent("Review", .finished, updated: "2026-12-21 10:00")
        agent.reason = .trigger(id: UUID(), name: "Review", event: "", url: nil)
        let facts = try await facts(agents: [agent], since: "2026-12-21 00:00", now: "2026-12-22 08:30", collector: gitHub(work(merged: merged)))
        #expect(facts.done.map(\.status) == ["an agent finished this yesterday", "merged my pull request on Wednesday"])
        // One I started myself is my work.
        agent.reason = .person(device: nil)
        #expect(try await self.facts(agents: [agent], since: "2026-12-21 00:00", now: "2026-12-22 08:30", collector: gitHub(work(merged: merged))).done.count == 1)
    }

    @Test func waitsForGitHubToWorkOutWhatCanBeMerged() async throws {
        func mine(_ state: String) -> String { work(mine: pullRequest(#""reviewDecision":"APPROVED","mergeStateStatus":"\#(state)""#)) }
        #expect(try await facts(collector: gitHub(mine("UNKNOWN"), mine("CLEAN"))).needsYou.map(\.status) == ["my pull request is approved and ready to merge"])
        let unknown = try await facts(collector: gitHub(mine("UNKNOWN"))).inProgress.map(\.status)
        #expect(unknown.count == 1 && unknown[0].hasPrefix("my pull request is open, approved, opened"))
        #expect(try await facts(collector: gitHub(mine("BLOCKED"))).inProgress.first?.status.contains("approved but not mergeable yet") == true)
    }

    @Test func saysWhenGitHubHeldSomethingBack() async throws {
        let errors = #","errors":[{"type":"FORBIDDEN","path":["mine","nodes",0],"message":"Resource protected by organization SAML enforcement."}]"#
        let facts = try await facts(collector: gitHub(work(mine: "null", errors: errors)))
        #expect(facts.gaps.first == "Some of GitHub is missing from this summary. Your GitHub login needs your organization’s approval. Run “gh auth refresh” in Terminal and allow it.")
        let other = try await self.facts(collector: gitHub(work(errors: #","errors":[{"message":"Something odd"}]"#)))
        #expect(other.gaps.first == "Some of GitHub is missing from this summary. GitHub said: Something odd")
    }

    @Test func waitsUntilTheMacIsOnline() async throws {
        let tries = Mutex(0)
        let client = GitHubClient { arguments, _ in
            guard arguments.contains("user") else { return .printed(#"{"data":{"merged":{"issueCount":0,"nodes":[]},"opened":{"issueCount":0,"nodes":[]},"reviewed":{"issueCount":0,"nodes":[]},"awaiting":{"issueCount":0,"nodes":[]},"mine":{"issueCount":0,"nodes":[]}}}"#) }
            return tries.withLock { $0 += 1; return $0 } < 4 ? .printed("", error: "error connecting to api.github.com", status: 1) : .printed("me")
        }
        let collector = SummaryCollector(github: client, jira: JiraClient(http: StubHTTP { _ in .init() }, secrets: StubSecrets()), pauses: (.zero, .zero))
        #expect(await collector.collect(from: .now, reviewSearch: "x", waitsForNetwork: true).github != nil)
        #expect(tries.withLock { $0 } == 4)
        // Someone who presses the button wants an answer now.
        tries.withLock { $0 = 0 }
        #expect(await collector.collect(from: .now, reviewSearch: "x").github == nil)
        #expect(tries.withLock { $0 } == 1)
        // Being signed out won't change by waiting.
        let signedOut = try self.collector(github: false, jira: false)
        #expect(await !signedOut.collect(from: .now, reviewSearch: "x", waitsForNetwork: true).isOffline)
    }

    @Test func aReviewSearchWithOrIsKeptTogether() async throws {
        let asked = Mutex<[String: Any?]>([:])
        let empty = work()
        let client = GitHubClient { arguments, input in
            if let input, let body = try JSONSerialization.jsonObject(with: input) as? [String: Any], let variables = body["variables"] as? [String: String] {
                asked.withLock { $0 = variables }
            }
            return .printed(arguments.contains("user") ? "me" : empty)
        }
        let collector = SummaryCollector(github: client, jira: JiraClient(http: StubHTTP { _ in .init() }, secrets: StubSecrets()))
        for (search, sent, type) in [("repo:a/x OR repo:b/y", "(repo:a/x OR repo:b/y)", "ISSUE_ADVANCED"), ("repo:a/x repo:b/y", "repo:a/x repo:b/y", "ISSUE")] {
            _ = await collector.collect(from: .now, reviewSearch: search)
            #expect(asked.withLock { $0["awaiting"] as? String } == "is:pr is:open archived:false draft:false \(sent) sort:created-asc")
            #expect(asked.withLock { $0["awaitingType"] as? String } == type)
        }
    }

    @Test func saysWhatItCouldNotRead() async throws {
        let facts = try await facts(collector: try collector(github: false, jira: false))
        #expect(facts.isEmpty)
        #expect(facts.gaps == [GitHubClient.signedOut, JiraClient.signedOut])
    }

    @Test func theSummaryLooksBackPastTheWeekend() throws {
        #expect(Engine.previousWorkingDay(before: try moment("2026-12-21 08:30"), calendar: losAngeles) == (try moment("2026-12-18 00:00")))
        #expect(Engine.previousWorkingDay(before: try moment("2026-12-20 08:30"), calendar: losAngeles) == (try moment("2026-12-18 00:00")))
        #expect(Engine.previousWorkingDay(before: try moment("2026-12-22 08:30"), calendar: losAngeles) == (try moment("2026-12-21 00:00")))
        // The clocks changed on that Sunday.
        #expect(Engine.previousWorkingDay(before: try moment("2026-03-09 08:30"), calendar: losAngeles) == (try moment("2026-03-06 00:00")))
    }

    // MARK: Writing

    private func writer(_ claude: StubClaude, collector: SummaryCollector? = nil) throws -> SummaryWriter {
        let now = try moment(Self.nowText)
        return SummaryWriter(claude: claude, collector: try collector ?? self.collector(), calendar: losAngeles, now: { now })
    }

    private static let good = """
    {"headline":"The export page needs fixes.",
     "yesterday":[{"text":"Merged the login fix.","facts":["acme/web#7","ABC-1"]}],
     "today":[{"text":"Continuing the export page.","facts":["ABC-2"]}],
     "blockers":[{"text":"Billing waits.","facts":["ABC-3"]},{"text":"Made up.","facts":["NOPE-1"]}],
     "needsYou":[{"text":"Fix the export page.","facts":["acme/web#8"]}]}
    """

    @Test func linksComeFromTheFacts() async throws {
        let claude = StubClaude(.success(Self.good))
        let summary = try await writer(claude).write(since: moment(Self.start), agents: [], recent: [], waitsForNetwork: false)
        #expect(summary.state == .ready && summary.headline == "The export page needs fixes.")
        #expect(summary.yesterday == [.init(text: "Merged the login fix.", url: URL(string: "https://github.com/acme/web/pull/7"))])
        // The made-up fact is dropped, and what Claude left out is added back.
        #expect(summary.blockers.map(\.text) == ["Billing waits.", "SSO for admins: my ticket is Blocked"])
        #expect(summary.needsYou.count == 3)
        #expect(summary.since == (try moment(Self.start)))

        let call = try #require(claude.calls.first)
        #expect(call.schema.contains(#""enum":["acme/web#10","acme/web#8","acme/web#9"]"#))
        #expect(call.prompt.contains(#""since":"since Friday""#))
        #expect(!call.prompt.contains("https://"))
    }

    @Test func fallsBackToAPlainList() async throws {
        let summary = try await writer(StubClaude(.failure(HostError("Offline.")))).write(since: moment(Self.start), agents: [], recent: [], waitsForNetwork: false)
        #expect(summary.state == .ready && summary.headline == "3 things need you.")
        #expect(summary.yesterday[0].text == "Login loop on Safari: moved ticket from In Progress to Done on Friday")
        #expect(summary.gaps.last?.contains("Offline.") == true)
    }

    @Test func nothingToSayNeedsNoClaude() async throws {
        let claude = StubClaude()
        let summary = try await writer(claude, collector: collector(github: false, jira: false)).write(since: moment(Self.start), agents: [], recent: [], waitsForNetwork: false)
        #expect(claude.calls.isEmpty)
        #expect(summary.headline == "Nothing to report from what Redcar could read.")
        #expect(summary.gaps.count == 2)
    }
}
#endif
