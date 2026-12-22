#if os(macOS)
import Foundation
import RedcarModel

/// Reads GitHub and Jira for the summary. A service that can't be read becomes a gap.
struct SummaryCollector: Sendable {
    var github = GitHubClient()
    var jira = JiraClient()

    /// How long to give GitHub to work out what can be merged, and a Mac that just woke to get online.
    var pauses = (mergeability: Duration.seconds(3), network: Duration.seconds(30))

    /// With `waitsForNetwork`, tries for ten minutes while nothing can be reached.
    func collect(from start: Date, reviewSearch: String, waitsForNetwork: Bool = false) async -> SummarySources {
        var sources = await collect(from: start, reviewSearch: reviewSearch)
        for _ in 0..<20 where waitsForNetwork && sources.isOffline && !Task.isCancelled {
            try? await Task.sleep(for: pauses.network)
            sources = await collect(from: start, reviewSearch: reviewSearch)
        }
        return sources
    }

    private func collect(from start: Date, reviewSearch: String) async -> SummarySources {
        async let github = Self.attempt("GitHub", signedOut: GitHubClient.signedOut) { try await readGitHub(from: start, reviewSearch: reviewSearch) }
        async let jira = Self.attempt("Jira", signedOut: JiraClient.signedOut) { try await readJira() }
        let (pullRequests, tickets) = await (github, jira)
        return SummarySources(
            github: pullRequests.value?.work, jira: tickets.value, gaps: [pullRequests.gap ?? pullRequests.value?.gap, tickets.gap].compactMap { $0 },
            isOffline: pullRequests.value == nil && tickets.value == nil && (pullRequests.isOffline || tickets.isOffline)
        )
    }

    private static func attempt<T: Sendable>(_ name: String, signedOut: String, _ read: () async throws -> T) async -> (value: T?, gap: String?, isOffline: Bool) {
        do {
            return (try await read(), nil, false)
        } catch {
            let failure = CheckFailure(error)
            return (nil, failure.message == signedOut ? signedOut : "\(name) is missing from this summary. \(reason(failure))", failure.isOffline)
        }
    }

    /// Nothing keeps trying here, and it need not say so.
    private static func reason(_ failure: CheckFailure) -> String { failure.message.replacing(/\ Redcar will [a-z ]+\./, with: "") }

    private func readGitHub(from start: Date, reviewSearch: String) async throws -> (work: SummarySources.GitHubWork, gap: String?) {
        let login = try await github.login()
        let day = start.formatted(.iso8601)
        let isAdvanced = GitHubClient.searchType(reviewSearch) != "ISSUE"
        let variables = [
            "login": login,
            "merged": "is:pr is:merged author:@me merged:>=\(day) sort:updated-desc",
            "opened": "is:pr author:@me created:>=\(day) sort:created-desc",
            "reviewed": "is:pr reviewed-by:@me -author:@me updated:>=\(day) sort:updated-desc",
            "mine": "is:pr is:open archived:false author:@me sort:updated-desc",
            "awaiting": "is:pr is:open archived:false draft:false \(isAdvanced ? "(\(reviewSearch))" : reviewSearch) sort:created-asc",
            "awaitingType": GitHubClient.searchType(reviewSearch),
        ]
        // One request; searching this way isn't subject to the much lower limit of REST search.
        func ask() async throws -> GitHubClient.Response<SummarySources.GitHubWork> {
            try await github.graphQL(SummarySources.GitHubWork.self, Self.query, variables: variables)
        }
        var response = try await ask()
        for _ in 0..<3 where response.data?.mine.pullRequests.contains(where: \.isBeingWorkedOut) == true {
            try await Task.sleep(for: pauses.mergeability)
            response = try await ask()
        }
        guard let work = response.data else { throw GitHubClient.failure(response.errors?.first?.message ?? "") }
        guard let error = response.errors?.first else { return (work, nil) }
        let known = GitHubClient.failure(error.message)
        return (work, "Some of GitHub is missing from this summary. " + (known.isOffline ? "GitHub said: \(PromptTemplate.oneLine(error.message, limit: 200))" : Self.reason(known)))
    }

    private func readJira() async throws -> SummarySources.JiraWork {
        guard let account = try jira.account() else { throw CheckFailure(JiraClient.signedOut) }
        let fields = ["summary", "status", "issuelinks"]
        async let me = jira.myself(as: account)
        async let moved = jira.search("status CHANGED BY currentUser() AFTER -\(SummaryFacts.lookbackDays)d ORDER BY created DESC", fields: fields, expand: "changelog", as: account)
        async let open = jira.search("assignee = currentUser() AND statusCategory != Done ORDER BY created DESC", fields: fields, as: account)
        return try await SummarySources.JiraWork(site: account.site, accountID: me.accountId, moved: moved, open: open)
    }

    private static let query = """
    query($login: String!, $merged: String!, $opened: String!, $reviewed: String!, $mine: String!, $awaiting: String!, $awaitingType: SearchType!) {
      merged: search(query: $merged, type: ISSUE, first: 100) { issueCount nodes { ...pr } }
      opened: search(query: $opened, type: ISSUE, first: 100) { issueCount nodes { ...pr } }
      reviewed: search(query: $reviewed, type: ISSUE, first: 100) { issueCount nodes { ...pr
        ... on PullRequest { reviews(author: $login, last: 20) { nodes { state submittedAt } } } } }
      awaiting: search(query: $awaiting, type: $awaitingType, first: 30) { issueCount nodes { ...pr } }
      mine: search(query: $mine, type: ISSUE, first: 40) { issueCount nodes { ...pr
        ... on PullRequest {
          reviewDecision mergeable mergeStateStatus
          latestOpinionatedReviews(first: 10) { nodes { state author { login } } }
          commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 60) { nodes {
            ... on CheckRun { name conclusion } ... on StatusContext { context state } } } } } } }
        } } }
    }
    fragment pr on PullRequest { number title url isDraft createdAt mergedAt updatedAt
      author { login } repository { nameWithOwner } }
    """
}
#endif
