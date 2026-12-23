#if os(macOS)
import Foundation
import RedcarModel

/// One thing that happened or stands open, with where it came from.
struct SummaryFact: Hashable, Sendable {
    /// `SHOP-148`, `acme/web#7` or `agent-2`. What Claude cites.
    var id: String
    var title: String
    /// "merged my pull request", "my ticket is Blocked".
    var status: String
    var at: Date?
    var url: URL?
    var agentID: Agent.ID?
}

/// Everything the summary may say, already sorted into its sections. All judgement about what
/// belongs where is made here, so Claude only has to word it.
struct SummaryFacts: Sendable {
    var now: Date
    var since: Date
    var done: [SummaryFact] = []
    var inProgress: [SummaryFact] = []
    var blocked: [SummaryFact] = []
    var needsYou: [SummaryFact] = []
    var gaps: [String] = []

    var isEmpty: Bool { done.isEmpty && inProgress.isEmpty && blocked.isEmpty && needsYou.isEmpty }
}

/// What GitHub and Jira answered, before any judgement.
struct SummarySources: Sendable {
    var github: GitHubWork?
    var jira: JiraWork?
    var gaps: [String] = []
    /// Nothing could be read and at least one service didn't even answer.
    var isOffline = false

    struct JiraWork: Sendable {
        var site: URL
        var accountID: String
        /// Tickets whose status I changed lately, with their history.
        var moved: [JiraClient.Issue]
        /// Tickets assigned to me that aren't done.
        var open: [JiraClient.Issue]
    }

    struct GitHubWork: Decodable, Sendable {
        var merged: Search
        var opened: Search
        var reviewed: Search
        var awaiting: Search
        var mine: Search

        struct Search: Decodable, Sendable {
            var issueCount: Int
            var nodes: [PullRequest?]
            /// Results that aren't pull requests come back empty.
            var pullRequests: [PullRequest] { nodes.compactMap { $0?.number == nil ? nil : $0 } }
        }

        struct Login: Decodable, Sendable { var login: String }
        struct List<Element: Decodable & Sendable>: Decodable, Sendable { var nodes: [Element?] }

        struct PullRequest: Decodable, Sendable {
            struct Repository: Decodable, Sendable { var nameWithOwner: String }
            struct Review: Decodable, Sendable { var state: String; var submittedAt: String?; var author: Login? }
            struct CommitNode: Decodable, Sendable { var commit: Commit }
            struct Commit: Decodable, Sendable { var statusCheckRollup: Rollup? }
            struct Rollup: Decodable, Sendable { var state: String; var contexts: List<Check>? }
            struct Check: Decodable, Sendable {
                var name: String?, conclusion: String?, context: String?, state: String?
                var failed: Bool { ["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"].contains(conclusion ?? state ?? "") }
            }
            var number: Int?
            var title: String?
            var url: URL?
            var isDraft: Bool?
            var createdAt: String?, mergedAt: String?, updatedAt: String?
            var author: Login?
            var repository: Repository?
            var reviews: List<Review>?
            var reviewDecision: String?
            var mergeable: String?
            var mergeStateStatus: String?
            var latestOpinionatedReviews: List<Review>?
            var commits: List<CommitNode>?

            var id: String { "\(repository?.nameWithOwner ?? "")#\(number ?? 0)" }
            /// GitHub works out whether something can be merged only when asked, and answers before it knows.
            var isBeingWorkedOut: Bool { isDraft != true && mergeStateStatus == "UNKNOWN" }
        }
    }
}

extension SummaryFacts {
    /// How far back work is collected, in case the last working day was a while ago.
    static let lookbackDays = 14

    init(_ sources: SummarySources, agents: [Agent], recent: [Activity], since: Date, now: Date, calendar: Calendar) {
        let day = DayNames(now: now, calendar: calendar)
        var gaps = sources.gaps
        if let github = sources.github {
            if [github.merged, github.opened, github.reviewed, github.awaiting, github.mine].contains(where: { $0.issueCount > $0.nodes.count }) {
                gaps.append("GitHub had more than fits here, so some older items are left out.")
            }
        }
        func work(since: Date) -> [SummaryFact] {
            (sources.github.map { Self.done($0, since: since) } ?? []) + (sources.jira.map { Self.done($0, since: since) } ?? [])
        }

        // Nothing since the last working day usually means a holiday: go back to when I last did something.
        // What triggers had agents do in the meantime doesn't count.
        var since = since
        let today = calendar.startOfDay(for: now)
        let mine = agents.filter { if case .person = $0.reason { true } else { false } }
        let latest = (work(since: .distantPast) + Self.agentsDone(mine, recent: [])).compactMap(\.at).filter { $0 < today }.max()
        if let latest, latest < since { since = calendar.startOfDay(for: latest) }

        self.init(now: now, since: since)
        self.gaps = gaps
        self.done = (Self.agentsDone(agents, recent: recent) + work(since: since)).filter { $0.at.map { $0 >= since && $0 <= now } ?? false }
            .sorted { ($0.at ?? now, $0.id) > ($1.at ?? now, $1.id) }
            .map { fact in
                var fact = fact
                if let at = fact.at { fact.status += " \(day.name(at))" }
                return fact
            }
        addGitHub(sources.github, day: day)
        addJira(sources.jira)
        addAgents(agents)

        // An agent's pull request says it all; the agent isn't separate news.
        func withoutEchoes(_ facts: [SummaryFact]) -> [SummaryFact] {
            let pullRequests = Set(facts.filter { $0.agentID == nil }.compactMap(\.url))
            return facts.filter { fact in
                guard fact.agentID != nil, let url = fact.url else { return true }
                return !pullRequests.contains(url)
            }
        }
        self.done = withoutEchoes(self.done)
        inProgress = withoutEchoes(inProgress)
    }

    // MARK: What I did

    private static func done(_ github: SummarySources.GitHubWork, since: Date) -> [SummaryFact] {
        var facts = github.merged.pullRequests.map { fact($0, "merged my pull request", at: $0.mergedAt) }
        facts += github.opened.pullRequests.filter { $0.mergedAt == nil }.map {
            fact($0, $0.isDraft == true ? "opened draft pull request" : "opened pull request", at: $0.createdAt)
        }
        facts += github.reviewed.pullRequests.compactMap { pullRequest in
            let reviews = (pullRequest.reviews?.nodes ?? []).compactMap { $0 }
                .filter { date($0.submittedAt).map { $0 >= since } ?? false }.sorted { ($0.submittedAt ?? "") < ($1.submittedAt ?? "") }
            guard let last = reviews.last else { return nil }
            let whose = "\(pullRequest.author?.login ?? "someone")’s pull request"
            // Where it ended up counts: people ask for changes first and approve later.
            let did = switch reviews.last(where: { ["CHANGES_REQUESTED", "APPROVED"].contains($0.state) })?.state {
            case "CHANGES_REQUESTED": "reviewed \(whose) and requested changes"
            case "APPROVED": "approved \(whose)"
            default: "commented on \(whose)"
            }
            return fact(pullRequest, did, at: last.submittedAt)
        }
        return facts
    }

    private static func done(_ jira: SummarySources.JiraWork, since: Date) -> [SummaryFact] {
        jira.moved.compactMap { issue in
            let moves = (issue.changelog?.histories ?? [])
                .filter { $0.author?.accountId == jira.accountID }
                .flatMap { history in history.items.filter { $0.field == "status" }.map { (at: date(history.created), item: $0) } }
                .filter { ($0.at ?? .distantPast) >= since }
                .sorted { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
            guard let first = moves.first, let last = moves.last, let from = first.item.fromString, let to = last.item.toString, from != to else { return nil }
            return SummaryFact(id: issue.key, title: issue.fields.summary ?? issue.key, status: "moved ticket from \(from) to \(to)", at: last.at, url: jira.site.appending(path: "browse/\(issue.key)"))
        }
    }

    private static func agentsDone(_ agents: [Agent], recent: [Activity]) -> [SummaryFact] {
        var facts = agents.enumerated().filter { $0.element.state == .finished }.map { i, agent in
            let result = agent.outcome.map { ": " + PromptTemplate.oneLine($0) } ?? ""
            return SummaryFact(id: "agent-\(i + 1)", title: agent.title, status: "an agent finished this\(result)", at: agent.updatedAt, url: agent.pullRequest?.url, agentID: agent.id)
        }
        // Agents that have been removed since still did their work.
        let known = Set(agents.map(\.id))
        var counted: Set<Agent.ID> = []
        // One that went back and forth finished many times. The last one counts.
        let removed = recent.filter { $0.kind == .finished && !($0.agentID.map(known.contains) ?? false) }.sorted { $0.date > $1.date }
            .filter { $0.agentID.map { counted.insert($0).inserted } ?? true }
        facts += removed.enumerated().map { i, activity in
            let title = activity.text.hasSuffix(" finished") ? String(activity.text.dropLast(" finished".count)) : activity.text
            return SummaryFact(id: "agent-\(agents.count + i + 1)", title: title, status: "an agent finished this", at: activity.date)
        }
        return facts
    }

    // MARK: Where things stand

    private mutating func addGitHub(_ github: SummarySources.GitHubWork?, day: DayNames) {
        guard let github else { return }
        needsYou += github.awaiting.pullRequests.map { pullRequest in
            let opened = Self.date(pullRequest.createdAt).map { ", opened \(day.name($0))" } ?? ""
            return Self.fact(pullRequest, "\(pullRequest.author?.login ?? "someone")’s pull request is waiting for my review\(opened)", at: nil)
        }
        var ready: [SummaryFact] = []
        for pullRequest in github.mine.pullRequests {
            let isDraft = pullRequest.isDraft == true
            let rollup = pullRequest.commits?.nodes.first??.commit.statusCheckRollup
            let reviews = (pullRequest.latestOpinionatedReviews?.nodes ?? []).compactMap { $0 }
            let asked = reviews.filter { $0.state == "CHANGES_REQUESTED" }.compactMap(\.author?.login)
            // Without required reviews there is no decision; count approvals.
            let isApproved = pullRequest.reviewDecision == "APPROVED"
                || pullRequest.reviewDecision == nil && asked.isEmpty && reviews.contains { $0.state == "APPROVED" }

            var problems: [String] = []
            if pullRequest.reviewDecision == "CHANGES_REQUESTED" || !asked.isEmpty {
                problems.append("changes requested" + (asked.isEmpty ? "" : " by \(asked.joined(separator: ", "))"))
            }
            if ["FAILURE", "ERROR"].contains(rollup?.state ?? "") {
                let failed = Set((rollup?.contexts?.nodes ?? []).compactMap { $0 }.filter(\.failed).compactMap { $0.name ?? $0.context }).sorted()
                let more = failed.count > 3 ? " and \(failed.count - 3) more" : ""
                problems.append("failing checks" + (failed.isEmpty ? "" : ": \(failed.prefix(3).joined(separator: ", "))\(more)"))
            }
            if pullRequest.mergeable == "CONFLICTING" { problems.append("merge conflicts") }

            let problemText = problems.joined(separator: "; ")
            if isDraft {
                // Drafts linger; only the ones touched in the last week are in progress.
                guard let updated = Self.date(pullRequest.updatedAt), day.daysAgo(updated) <= 7 else { continue }
                inProgress.append(Self.fact(pullRequest, "my draft pull request" + (problems.isEmpty ? "" : " has \(problemText)"), at: nil))
            } else if !problems.isEmpty {
                needsYou.append(Self.fact(pullRequest, "my pull request has \(problemText)", at: nil))
            } else if isApproved, ["CLEAN", "HAS_HOOKS", "UNSTABLE"].contains(pullRequest.mergeStateStatus ?? "") {
                ready.append(Self.fact(pullRequest, "my pull request is approved and ready to merge", at: nil))
            } else {
                let opened = Self.date(pullRequest.createdAt).map { ", opened \(day.name($0))" } ?? ""
                let standing = !isApproved ? "waiting for review" : pullRequest.isBeingWorkedOut ? "approved" : "approved but not mergeable yet"
                inProgress.append(Self.fact(pullRequest, "my pull request is open, " + standing
                    + (rollup?.state == "PENDING" ? ", checks running" : "") + opened, at: nil))
            }
        }
        needsYou += ready
    }

    private mutating func addJira(_ jira: SummarySources.JiraWork?) {
        guard let jira else { return }
        for issue in jira.open {
            guard let status = issue.fields.status else { continue }
            let isUnderWay = status.statusCategory?.key == "indeterminate"
            let blockers = (issue.fields.issuelinks ?? []).compactMap { link -> String? in
                guard let other = link.inwardIssue, link.type?.inward?.localizedCaseInsensitiveContains("block") == true,
                      let state = other.fields?.status, !state.isDone else { return nil }
                return "\(other.key) (\(state.name))"
            }
            let soundsBlocked = ["block", "on hold", "impede"].contains { status.name.localizedCaseInsensitiveContains($0) }
            let because = blockers.isEmpty ? "" : ", blocked by \(blockers.joined(separator: ", "))"
            let fact = SummaryFact(id: issue.key, title: issue.fields.summary ?? issue.key, status: "my ticket is \(status.name)\(because)", url: jira.site.appending(path: "browse/\(issue.key)"))
            if soundsBlocked || isUnderWay && !blockers.isEmpty { blocked.append(fact) } else if isUnderWay { inProgress.append(fact) }
        }
    }

    private mutating func addAgents(_ agents: [Agent]) {
        for (i, agent) in agents.enumerated() {
            func fact(_ status: String) -> SummaryFact {
                SummaryFact(id: "agent-\(i + 1)", title: agent.title, status: status, url: agent.pullRequest?.url, agentID: agent.id)
            }
            switch agent.state {
            case .waiting:
                needsYou.insert(fact("an agent is waiting for my answer: \(PromptTemplate.oneLine(agent.request?.summary ?? agent.activity))"), at: 0)
            case .failed where agent.isUnread || agent.updatedAt >= since:
                needsYou.append(fact("an agent failed: \(PromptTemplate.oneLine(agent.activity))"))
            case .finished where agent.isUnread:
                needsYou.append(fact("an agent finished this and I haven’t looked at the result"))
            case .working, .queued:
                inProgress.append(fact(agent.state == .queued ? "an agent is queued to start this" : "an agent is working on this"))
            case .failed, .finished, .stopped: break
            }
        }
    }

    // MARK: Helpers

    private static func fact(_ pullRequest: SummarySources.GitHubWork.PullRequest, _ status: String, at: String?) -> SummaryFact {
        SummaryFact(id: pullRequest.id, title: pullRequest.title ?? pullRequest.id, status: status, at: date(at), url: pullRequest.url)
    }

    /// GitHub's `2026-12-21T09:00:00Z` or Jira's `2026-12-21T09:00:00.000-0700`.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXX"
        return formatter.date(from: text)
    }
}

/// "today", "yesterday", "on Friday".
struct DayNames {
    var now: Date
    var calendar: Calendar

    func daysAgo(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    }

    func name(_ date: Date) -> String {
        switch daysAgo(date) {
        case ...0: "today"
        case 1: "yesterday"
        case 2..<7: "on \(weekday(date))"
        case 7...14: "on \(date.formatted(style.month(.wide).day()))"
        default: "more than two weeks ago"
        }
    }

    /// The period as a phrase: "yesterday", "since Friday".
    func since(_ date: Date) -> String {
        switch daysAgo(date) {
        case ...0: "today"
        case 1: "yesterday"
        case 2..<7: "since \(weekday(date))"
        default: "since \(date.formatted(style.month(.wide).day()))"
        }
    }

    func weekday(_ date: Date) -> String { date.formatted(style.weekday(.wide)) }

    /// English, because it goes into an English prompt.
    private var style: Date.FormatStyle { Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone) }
}
#endif
