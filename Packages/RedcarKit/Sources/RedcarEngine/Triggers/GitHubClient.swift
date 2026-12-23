#if os(macOS)
import Foundation
import RedcarModel

/// GitHub through `gh`, with whatever login the user's terminal has.
struct GitHubClient: Sendable {
    typealias Runner = @Sendable (_ arguments: [String], _ input: Data?) async throws -> Shell.Output

    var run: Runner = { arguments, input in
        try await Shell.run("gh", arguments, environment: ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"], input: input, timeout: .seconds(45))
    }

    struct GraphQLError: Decodable {
        /// The first step of the path: which search in a batch it is about.
        var field: String?
        var type: String?
        var message: String

        private enum CodingKeys: CodingKey { case path, type, message }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            type = try? values.decode(String.self, forKey: .type)
            message = (try? values.decode(String.self, forKey: .message)) ?? "Unknown error"
            if var path = try? values.nestedUnkeyedContainer(forKey: .path) { field = try? path.decode(String.self) }
        }
    }

    struct Response<Value: Decodable>: Decodable {
        var data: Value?
        var errors: [GraphQLError]?
    }

    /// Throws `CheckFailure` unless GitHub answered. An answer may still carry errors.
    func graphQL<Value: Decodable>(_ type: Value.Type, _ query: String, variables: [String: Any]) async throws -> Response<Value> {
        let output = try await runGH(["api", "graphql", "--input", "-"], input: JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]))
        if let response = try? JSONDecoder().decode(Response<Value>.self, from: output.stdout), response.data != nil || response.errors?.isEmpty == false {
            if let limit = response.errors?.first(where: { $0.type == "RATE_LIMITED" }) { throw Self.failure(limit.message) }
            return response
        }
        throw Self.failure(output.errorText, status: output.status)
    }

    func login() async throws -> String {
        let output = try await runGH(["api", "user", "--jq", ".login"])
        let name = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard output.succeeded, !name.isEmpty else { throw Self.failure(output.errorText, status: output.status) }
        return name
    }

    private func runGH(_ arguments: [String], input: Data? = nil) async throws -> Shell.Output {
        do {
            return try await run(arguments, input)
        } catch let error as HostError where error == Shell.missing("gh") {
            throw CheckFailure(Self.notInstalled)
        }
    }

    static let notInstalled = "GitHub’s command line tool isn’t installed. Run “brew install gh”, then “gh auth login” in Terminal."
    static let signedOut = "Not signed in to GitHub. Run “gh auth login” in Terminal."

    static func failure(_ text: String, status: Int32 = 1) -> CheckFailure {
        func mentions(_ words: String...) -> Bool { words.contains { text.localizedCaseInsensitiveContains($0) } }
        if status == 4 || mentions("gh auth login") { return CheckFailure(signedOut) }
        if mentions("HTTP 401", "Bad credentials") { return CheckFailure("GitHub no longer accepts your login. Run “gh auth login” in Terminal.") }
        if mentions("rate limit") { return CheckFailure("GitHub’s hourly limit is used up. Redcar will try again soon.", retryAfter: 900) }
        if mentions("SAML") || text.contains(/\bSSO\b/) { return CheckFailure("Your GitHub login needs your organization’s approval. Run “gh auth refresh” in Terminal and allow it.") }
        if mentions("HTTP 5") { return CheckFailure("GitHub is having trouble. Redcar will keep trying.") }
        return CheckFailure("Couldn’t reach GitHub. Redcar will keep trying.", isOffline: true)
    }
}

/// Runs every GitHub trigger's search in one request.
extension GitHubClient: ItemSource {
    private struct Answer: Decodable {
        struct Viewer: Decodable { var url: URL }
        /// The person whose login this is, by an address that also names the host.
        var viewer: Viewer?
        var pages: [String: Page?]

        init(from decoder: any Decoder) throws {
            struct Name: CodingKey {
                var stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }
            let values = try decoder.container(keyedBy: Name.self)
            viewer = try? values.decode(Viewer.self, forKey: Name(stringValue: "viewer"))
            pages = try values.allKeys.filter { $0.stringValue != "viewer" }.reduce(into: [:]) { $0[$1.stringValue] = .some(try values.decodeIfPresent(Page.self, forKey: $1)) }
        }
    }

    private struct Page: Decodable {
        struct Info: Decodable { var hasNextPage: Bool; var endCursor: String? }
        struct Node: Decodable {
            struct Author: Decodable { var login: String }
            struct Repository: Decodable { var nameWithOwner: String }
            var __typename: String
            var id: String?
            var number: Int?
            var title: String?
            var url: URL?
            var author: Author?
            var repository: Repository?
        }
        var issueCount: Int
        var pageInfo: Info
        var nodes: [Node?]
    }

    private struct Reading {
        var query: String
        var cursor: String?
        var total: Int?
        /// Something came or went between pages, so an item may have been missed.
        var changed = false
        var items: [FoundItem] = []
        var ids: Set<String> = []
        var account = ""
    }

    /// As many searches as one request may hold.
    private static var batchSize: Int { 10 }

    func matches(_ queries: [String]) async -> [String: Result<FoundList, CheckFailure>] {
        let queries = Array(Set(queries)).sorted()
        var results: [String: Result<FoundList, CheckFailure>] = [:]
        for start in stride(from: 0, to: queries.count, by: Self.batchSize) {
            let batch = Array(queries[start..<min(start + Self.batchSize, queries.count)])
            var readings = await read(batch, into: &results)
            let unsettled = readings.filter { $0.changed || ($0.total ?? 0) > 100 && $0.ids.count != $0.total }
            if !unsettled.isEmpty {
                // Two readings that agree are right even if GitHub's own count isn't.
                let again = await read(unsettled.map(\.query), into: &results)
                for second in again {
                    guard let i = readings.firstIndex(where: { $0.query == second.query }) else { continue }
                    if second.ids == readings[i].ids || (!second.changed && second.ids.count == second.total) {
                        readings[i] = second
                    } else {
                        readings.remove(at: i)
                        results[second.query] = .failure(CheckFailure("The list kept changing while Redcar read it. It will try again."))
                    }
                }
            }
            for reading in readings where results[reading.query] == nil { results[reading.query] = .success(FoundList(items: reading.items, account: reading.account)) }
        }
        return results
    }

    /// Reads every page. Searches that fail go straight into `results`.
    private func read(_ queries: [String], into results: inout [String: Result<FoundList, CheckFailure>]) async -> [Reading] {
        var pending = queries.map { Reading(query: $0) }
        var done: [Reading] = []
        while !pending.isEmpty {
            var declarations: [String] = [], searches: [String] = [], variables: [String: Any] = [:]
            for (i, reading) in pending.enumerated() {
                declarations.append("$q\(i): String!, $c\(i): String")
                searches.append("q\(i): search(query: $q\(i), type: \(Self.searchType(reading.query)), first: 100, after: $c\(i)) { ...page }")
                variables["q\(i)"] = Self.searchText(reading.query)
                variables["c\(i)"] = reading.cursor ?? NSNull()
            }
            let query = """
            query(\(declarations.joined(separator: ", "))) { viewer { url } \(searches.joined(separator: " ")) }
            fragment page on SearchResultItemConnection { issueCount pageInfo { hasNextPage endCursor } nodes { __typename
              ... on Issue { id number title url author { login } repository { nameWithOwner } }
              ... on PullRequest { id number title url author { login } repository { nameWithOwner } } } }
            """
            let response: Response<Answer>
            do {
                response = try await graphQL(Answer.self, query, variables: variables)
            } catch {
                for reading in pending { results[reading.query] = .failure(CheckFailure(error)) }
                return done
            }
            let errors = response.errors ?? []
            let culprits = Set(errors.compactMap(\.field)).intersection(pending.indices.map { "q\($0)" })
            if let error = errors.first, culprits.isEmpty {
                for reading in pending { results[reading.query] = .failure(Self.failure(error.message)) }
                return done
            }
            var next: [Reading] = []
            for (i, var reading) in pending.enumerated() {
                if let error = errors.first(where: { $0.field == "q\(i)" }) {
                    results[reading.query] = .failure(Self.searchFailure(error))
                } else if let page = response.data?.pages["q\(i)"] ?? nil {
                    reading.changed = reading.changed || (reading.total != nil && reading.total != page.issueCount)
                    reading.total = page.issueCount
                    reading.account = response.data?.viewer?.url.absoluteString ?? ""
                    if page.issueCount > CheckFailure.mostItems { results[reading.query] = .failure(.tooMany); continue }
                    for item in page.nodes.compactMap({ $0.flatMap(Self.item) }) where reading.ids.insert(item.id).inserted { reading.items.append(item) }
                    if page.pageInfo.hasNextPage, let cursor = page.pageInfo.endCursor, cursor != reading.cursor {
                        reading.cursor = cursor
                        next.append(reading)
                    } else {
                        done.append(reading)
                    }
                } else if !culprits.isEmpty {
                    // One bad search spoils the whole answer. Ask again without it.
                    next.append(reading)
                } else {
                    results[reading.query] = .failure(Self.failure(""))
                }
            }
            pending = next
        }
        return done
    }

    func addingDetails(to items: [FoundItem]) async throws -> [FoundItem] {
        struct Found: Decodable {
            struct Node: Decodable { var id: String?; var body: String? }
            var nodes: [Node?]
        }
        var bodies: [String: String] = [:]
        for start in stride(from: 0, to: items.count, by: 50) {
            let ids = items[start..<min(start + 50, items.count)].map(\.remoteID)
            let response = try await graphQL(Found.self, """
            query($ids: [ID!]!) { nodes(ids: $ids) { ... on Issue { id body } ... on PullRequest { id body } } }
            """, variables: ["ids": ids])
            guard let found = response.data else { throw Self.failure(response.errors?.first?.message ?? "") }
            for case let node? in found.nodes { if let id = node.id { bodies[id] = node.body } }
        }
        return items.map { item in
            var item = item
            item.fields["details"] = bodies[item.remoteID]?.shortened()
            return item
        }
    }

    /// Newest first whatever the user asked for, so that pages don't shuffle while being read.
    static func searchText(_ query: String) -> String {
        query.replacing(/(^|\s)sort:\S+/.ignoresCase(), with: "").trimmingCharacters(in: .whitespacesAndNewlines) + " sort:created-desc"
    }

    /// GitHub's older search finds nothing, without an error, for OR, AND and parentheses. The newer one
    /// understands them, but takes "repo:a repo:b" to mean both at once, so it isn't for everything.
    static func searchType(_ query: String) -> String {
        let bare = query.replacing(/"[^"]*"/, with: "x")
        return bare.contains(/[()]|(^|\s)(OR|AND)(\s|$)/) ? "ISSUE_ADVANCED" : "ISSUE"
    }

    private static func searchFailure(_ error: GraphQLError) -> CheckFailure {
        let known = failure(error.message)
        if error.type != "UNPROCESSABLE", known != failure("") { return known }
        return CheckFailure("GitHub didn’t understand this search: \(PromptTemplate.oneLine(error.message, limit: 200))")
    }

    private static func item(_ node: Page.Node) -> FoundItem? {
        guard let remoteID = node.id, let number = node.number, let title = node.title, let url = node.url, let repo = node.repository?.nameWithOwner else { return nil }
        let author = node.author?.login ?? "someone"
        let key = "\(repo.split(separator: "/").last ?? "")#\(number)"
        return FoundItem(
            id: url.absoluteString, title: title, url: url,
            fields: ["key": key, "repo": repo, "number": String(number), "author": author],
            summary: "\(node.__typename == "PullRequest" ? "Pull request" : "Issue") \(key) from \(author)",
            remoteID: remoteID
        )
    }
}
#endif
