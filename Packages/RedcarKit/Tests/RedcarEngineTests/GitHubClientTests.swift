#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

/// A GitHub with made-up pull requests per search, answering 100 at a time as the real one does.
private final class FakeGitHub: Sendable {
    struct Request: Sendable { var searches: [String: (query: String, after: Int)] }
    private let state: Mutex<(lists: [String: [Int]], requests: [Request], beforeAnswer: (@Sendable (Int, inout [String: [Int]]) -> Void)?)>

    init(_ lists: [String: [Int]], beforeAnswer: (@Sendable (_ request: Int, inout [String: [Int]]) -> Void)? = nil) {
        state = Mutex((lists, [], beforeAnswer))
    }

    var requests: [Request] { state.withLock { $0.requests } }
    var client: GitHubClient { GitHubClient { _, input in try self.answer(input ?? Data()) } }

    private func answer(_ input: Data) throws -> Shell.Output {
        let body = try #require(try JSONSerialization.jsonObject(with: input) as? [String: Any])
        let variables = try #require(body["variables"] as? [String: Any])
        var request = Request(searches: [:])
        for (name, value) in variables where name.hasPrefix("q") {
            let after = (variables["c" + name.dropFirst()] as? String).flatMap(Int.init) ?? 0
            request.searches[name] = ((value as? String ?? "").replacingOccurrences(of: " sort:created-desc", with: ""), after)
        }
        return state.withLock { state in
            state.requests.append(request)
            state.beforeAnswer?(state.requests.count, &state.lists)
            for (name, search) in request.searches where search.query == "bad" {
                return .printed(#"{"errors":[{"type":"UNPROCESSABLE","path":["\#(name)"],"message":"Unknown issue status."}]}"#, error: "gh: Unknown issue status.", status: 1)
            }
            let pages = request.searches.map { name, search in
                let all = state.lists[search.query] ?? []
                let page = all.dropFirst(search.after).prefix(100)
                let nodes = page.map { #"{"__typename":"PullRequest","id":"N\#($0)","number":\#($0),"title":"T\#($0)","url":"https://github.com/acme/web/pull/\#($0)","author":{"login":"sam"},"repository":{"nameWithOwner":"acme/web"}}"# }
                let more = search.after + 100 < all.count
                return #""\#(name)":{"issueCount":\#(all.count),"pageInfo":{"hasNextPage":\#(more),"endCursor":"\#(search.after + 100)"},"nodes":[\#(nodes.joined(separator: ","))]}"#
            }
            return .printed(#"{"data":{"viewer":{"url":"https://github.com/me"},\#(pages.joined(separator: ","))}}"#)
        }
    }
}

@Suite struct GitHubClientTests {
    @Test func readsSeveralSearchesAtOnce() async throws {
        let github = FakeGitHub(["a": [3, 2], "b": []])
        let results = await github.client.matches(["a", "b"])
        let items = try #require(try results["a"]?.get().items)
        #expect(items.map(\.id) == ["https://github.com/acme/web/pull/3", "https://github.com/acme/web/pull/2"])
        #expect(items[0].fields == ["key": "web#3", "repo": "acme/web", "number": "3", "author": "sam"])
        #expect(items[0].summary == "Pull request web#3 from sam")
        #expect(try results["b"]?.get().items == [])
        #expect(github.requests.count == 1)
    }

    @Test func remembersByWhatNeverChangesAndWhoseListItIs() async throws {
        let list = try #require(try await FakeGitHub(["a": [3]]).client.matches(["a"])["a"]?.get())
        #expect(list.account == "https://github.com/me" && list.items.map(\.lastingID) == ["N3"])
    }

    @Test(arguments: [
        ("is:pr is:open (repo:a/x OR repo:b/y)", "ISSUE_ADVANCED"), ("is:pr AND author:@me", "ISSUE_ADVANCED"), ("OR", "ISSUE_ADVANCED"),
        ("repo:a/x repo:b/y is:pr", "ISSUE"), ("is:pr \"this OR (that)\"", "ISSUE"), ("is:issue ORDER", "ISSUE"),
    ])
    func usesTheSearchThatUnderstandsIt(query: String, type: String) {
        #expect(GitHubClient.searchType(query) == type)
    }

    @Test func splitsManySearchesIntoBatches() async throws {
        let github = FakeGitHub([:])
        #expect(await github.client.matches((0..<23).map { "s\($0)" }).count == 23)
        #expect(github.requests.map(\.searches.count) == [10, 10, 3])
    }

    @Test func readsLongListsToTheEnd() async throws {
        let github = FakeGitHub(["long": Array((1...250).reversed()), "short": [1]])
        let results = await github.client.matches(["long", "short"])
        #expect(try results["long"]?.get().items.count == 250)
        #expect(github.requests.map(\.searches.count) == [2, 1, 1])
    }

    @Test func refusesListsItCannotReadWhole() async throws {
        #expect(await FakeGitHub(["long": Array(1...1001)]).client.matches(["long"])["long"] == .failure(.tooMany))
    }

    @Test func oneBadSearchDoesNotSpoilTheOthers() async throws {
        let github = FakeGitHub(["a": [1]])
        let results = await github.client.matches(["a", "bad"])
        #expect(try results["a"]?.get().items.count == 1)
        #expect(results["bad"] == .failure(CheckFailure("GitHub didn’t understand this search: Unknown issue status.")))
    }

    /// When something leaves while pages are being read, what follows moves up and one is missed.
    @Test func readsAgainWhenTheListMoves() async throws {
        let github = FakeGitHub(["long": Array((1...250).reversed())]) { request, lists in
            if request == 2 { lists["long"]?.removeFirst() }
        }
        let items = try #require(try await github.client.matches(["long"])["long"]?.get().items)
        #expect(Set(items.compactMap { Int($0.fields["number"] ?? "") }) == Set(1...249))
    }

    @Test func givesUpOnAListThatNeverHoldsStill() async throws {
        let github = FakeGitHub(["long": Array((1...250).reversed())]) { _, lists in lists["long"]?.removeFirst() }
        let result = await github.client.matches(["long"])["long"]
        #expect(result == .failure(CheckFailure("The list kept changing while Redcar read it. It will try again.")))
    }

    @Test(arguments: [
        (Shell.Output.printed("", error: "To get started with GitHub CLI, please run:  gh auth login", status: 4), "Not signed in"),
        (.printed(#"{"message":"Bad credentials"}"#, error: "gh: Bad credentials (HTTP 401)", status: 1), "no longer accepts"),
        (.printed("", error: "dial tcp: connection refused", status: 1), "Couldn’t reach"),
        (.printed(#"{"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded"}]}"#, status: 1), "limit is used up"),
        (.printed(#"{"data":{"q0":null},"errors":[{"type":"FORBIDDEN","path":["q0"],"message":"Resource protected by organization SAML enforcement."}]}"#, status: 1), "organization’s approval"),
        (.printed("<html>oops"), "Couldn’t reach"),
        (.printed(#"{"data":{}}"#), "Couldn’t reach"),
    ])
    func saysWhatIsWrong(output: Shell.Output, words: String) async {
        guard case .failure(let failure) = await GitHubClient(run: { _, _ in output }).matches(["q"])["q"] else { Issue.record("Should have failed"); return }
        #expect(failure.message.contains(words))
    }

    @Test func withoutGHItSaysHowToInstallIt() async {
        let client = GitHubClient { _, _ in try await Shell.run("gh", environment: ["PATH": "/nowhere"]) }
        #expect(await client.matches(["q"])["q"] == .failure(CheckFailure(GitHubClient.notInstalled)))
    }

    @Test func addsDescriptions() async throws {
        let client = GitHubClient { _, _ in .printed(#"{"data":{"nodes":[{"id":"N1","body":"Please"},null]}}"#) }
        let item = FoundItem(id: "x", title: "", summary: "", remoteID: "N1")
        #expect(try await client.addingDetails(to: [item])[0].fields["details"] == "Please")
    }

    @Test func alwaysReadsNewestFirst() {
        #expect(GitHubClient.searchText("is:pr sort:updated-asc author:@me") == "is:pr author:@me sort:created-desc")
    }
}
#endif
