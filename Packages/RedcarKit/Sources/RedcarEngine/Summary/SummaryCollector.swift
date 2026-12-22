#if os(macOS)
import Foundation
import RedcarModel

/// Reads GitHub and Jira for the summary. A service that can't be read becomes a gap.
struct SummaryCollector: Sendable {
    var github = GitHubClient()
    var jira = JiraClient()

    func collect(from start: Date, reviewSearch: String) async -> SummarySources {
        async let github = Self.attempt("GitHub", signedOut: GitHubClient.signedOut) { try await readGitHub(from: start, reviewSearch: reviewSearch) }
        async let jira = Self.attempt("Jira", signedOut: JiraClient.signedOut) { try await readJira() }
        let (pullRequests, tickets) = await (github, jira)
        return SummarySources(github: pullRequests.value, jira: tickets.value, gaps: [pullRequests.gap, tickets.gap].compactMap { $0 })
    }

    private static func attempt<T: Sendable>(_ name: String, signedOut: String, _ read: () async throws -> T) async -> (value: T?, gap: String?) {
        do {
            return (try await read(), nil)
        } catch {
            let message = CheckFailure(error).message
            // Nothing keeps trying here, and it need not say so.
            let reason = message.replacing(/\ Redcar will [a-z ]+\./, with: "")
            return (nil, message == signedOut ? message : "\(name) is missing from this summary. \(reason)")
        }
    }

    private func readGitHub(from start: Date, reviewSearch: String) async throws -> SummarySources.GitHubWork {
        let login = try await github.login()
        let day = start.formatted(.iso8601)
        // One request; searching this way isn't subject to the much lower limit of REST search.
        let response = try await github.graphQL(SummarySources.GitHubWork.self, Self.query, variables: [
            "login": login,
            "merged": "is:pr is:merged author:@me merged:>=\(day) sort:updated-desc",
            "opened": "is:pr author:@me created:>=\(day) sort:created-desc",
            "reviewed": "is:pr reviewed-by:@me -author:@me updated:>=\(day) sort:updated-desc",
            "mine": "is:pr is:open archived:false author:@me sort:updated-desc",
            "awaiting": "is:pr is:open archived:false draft:false \(reviewSearch) sort:created-asc",
        ])
        guard let work = response.data else { throw GitHubClient.failure(response.errors?.first?.message ?? "") }
        return work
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
    query($login: String!, $merged: String!, $opened: String!, $reviewed: String!, $mine: String!, $awaiting: String!) {
      merged: search(query: $merged, type: ISSUE, first: 100) { issueCount nodes { ...pr } }
      opened: search(query: $opened, type: ISSUE, first: 100) { issueCount nodes { ...pr } }
      reviewed: search(query: $reviewed, type: ISSUE, first: 100) { issueCount nodes { ...pr
        ... on PullRequest { reviews(author: $login, last: 20) { nodes { state submittedAt } } } } }
      awaiting: search(query: $awaiting, type: ISSUE, first: 30) { issueCount nodes { ...pr } }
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
