#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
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

    @Test func goesBackFurtherAfterTimeOff() async throws {
        let facts = try await facts(since: "2026-12-29 00:00", now: "2026-12-30 08:30")
        #expect(facts.since == (try moment("2026-12-18 00:00")))
        #expect(facts.done.count == 2)
    }

    @Test func saysWhatItCouldNotRead() async throws {
        let facts = try await facts(collector: try collector(github: false, jira: false))
        #expect(facts.isEmpty)
        #expect(facts.gaps == [GitHubClient.signedOut, JiraClient.signedOut])
    }

    @Test func previousWorkdaySkipsTheWeekend() throws {
        #expect(SummaryWriter.previousWorkday(before: try moment("2026-12-21 08:30"), calendar: losAngeles) == (try moment("2026-12-18 00:00")))
        #expect(SummaryWriter.previousWorkday(before: try moment("2026-12-22 08:30"), calendar: losAngeles) == (try moment("2026-12-21 00:00")))
        #expect(SummaryWriter.previousWorkday(before: try moment("2026-03-09 08:30"), workdays: Set(1...7), calendar: losAngeles) == (try moment("2026-03-08 00:00")))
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
        let summary = try await writer(claude).write(since: moment(Self.start), agents: [], recent: [])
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
        let summary = try await writer(StubClaude(.failure(HostError("Offline.")))).write(since: moment(Self.start), agents: [], recent: [])
        #expect(summary.state == .ready && summary.headline == "3 things need you.")
        #expect(summary.yesterday[0].text == "Login loop on Safari: moved ticket from In Progress to Done on Friday")
        #expect(summary.gaps.last?.contains("Offline.") == true)
    }

    @Test func nothingToSayNeedsNoClaude() async throws {
        let claude = StubClaude()
        let summary = try await writer(claude, collector: collector(github: false, jira: false)).write(since: moment(Self.start), agents: [], recent: [])
        #expect(claude.calls.isEmpty)
        #expect(summary.headline == "Nothing to report from what Redcar could read.")
        #expect(summary.gaps.count == 2)
    }
}
#endif
