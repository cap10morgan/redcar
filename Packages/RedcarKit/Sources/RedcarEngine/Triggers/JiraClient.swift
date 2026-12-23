#if os(macOS)
import Foundation
import RedcarModel

protocol HTTPSending: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Keeps nothing between requests and never follows a redirect, which could carry the token elsewhere.
final class PrivateHTTP: NSObject, HTTPSending, URLSessionTaskDelegate {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 60
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct JiraAccount: Codable, Hashable, Sendable {
    /// `https` and a host, nothing else.
    var site: URL
    var email: String
    var token: String

    init(site: String, email: String, token: String) throws {
        self.site = try Self.address(from: site)
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.email.contains("@"), !self.email.contains(":") else { throw HostError("Enter the email address you use for Jira.") }
        guard !self.token.isEmpty else { throw HostError("Enter an API token. You can make one at id.atlassian.com, under Security.") }
    }

    /// `acme`, `acme.atlassian.net` or any address copied from the browser. The token only ever
    /// goes to this host, so anything that could make it ambiguous is refused.
    static func address(from text: String) throws -> URL {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw HostError("Enter your Jira site, such as acme.atlassian.net.") }
        let hasScheme = text.contains("://")
        guard let typed = URLComponents(string: hasScheme ? text : "https://\(text)"), let host = typed.host?.lowercased(),
              typed.user == nil, typed.password == nil,
              host.wholeMatch(of: /[a-z0-9]([a-z0-9\-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)*/) != nil else {
            throw HostError("“\(text.prefix(100))” isn’t a Jira site. Enter it like acme.atlassian.net.")
        }
        guard typed.scheme?.lowercased() == "https" else {
            throw HostError("Redcar only sends your token over a secure connection. Use an address that starts with https.")
        }
        var address = URLComponents()
        address.scheme = "https"
        address.host = host.contains(".") ? host : "\(host).atlassian.net"
        address.port = typed.port
        guard let url = address.url else { throw HostError("“\(text.prefix(100))” isn’t a Jira site. Enter it like acme.atlassian.net.") }
        return url
    }
}

/// Jira Cloud over REST with the user's email and API token.
struct JiraClient: Sendable {
    var http: any HTTPSending = PrivateHTTP()
    var secrets: any SecretStoring

    static let signedOut = "Not signed in to Jira. Sign in under Settings."
    static let rejected = "Jira no longer accepts your token. Sign in again under Settings."

    struct Person: Decodable, Sendable {
        var accountId: String
        var displayName: String
    }

    struct Issue: Decodable, Sendable {
        struct Status: Decodable, Sendable {
            struct Category: Decodable, Sendable { var key: String }
            var name: String
            var statusCategory: Category?
            var isDone: Bool { statusCategory?.key == "done" }
        }
        struct Link: Decodable, Sendable {
            struct Kind: Decodable, Sendable { var inward: String? }
            struct Other: Decodable, Sendable {
                struct Fields: Decodable, Sendable { var status: Status? }
                var key: String
                var fields: Fields?
            }
            var type: Kind?
            var inwardIssue: Other?
        }
        struct Fields: Decodable, Sendable {
            typealias Lenient = PullRequestQuery.Lenient
            struct Name: Decodable, Sendable { var displayName: String? }
            struct Named: Decodable, Sendable { var name: String }
            struct Project: Decodable, Sendable { var key: String; var name: String? }
            struct Parent: Decodable, Sendable {
                struct Fields: Decodable, Sendable { var summary: String? }
                var key: String
                var fields: Fields?
            }
            var summary: String?
            var status: Status?
            var reporter: Name?
            var issuelinks: [Link]?
            var description: RichText?
            // Only hints about the project the work is in, so an odd one is as good as none.
            var project: Lenient<Project>?
            var components: Lenient<[Lenient<Named>]>?
            var labels: Lenient<[Lenient<String>]>?
            var parent: Lenient<Parent>?
            var issuetype: Lenient<Named>?

            /// What helps to tell which project an issue belongs to. None of these is a placeholder.
            var hints: [String: String] {
                [
                    "project": project?.value.map { project in project.name.map { "\($0) (\(project.key))" } ?? project.key },
                    "components": components?.value?.compactMap(\.value?.name).joined(separator: ", "),
                    "labels": labels?.value?.compactMap(\.value).joined(separator: ", "),
                    "parent": parent?.value.map { parent in parent.fields?.summary.map { "\(parent.key): \($0)" } ?? parent.key },
                    "type": issuetype?.value?.name,
                ].compactMapValues { $0.map { PromptTemplate.oneLine($0) } }.filter { !$0.value.isEmpty }
            }
        }
        struct Changelog: Decodable, Sendable {
            struct Author: Decodable, Sendable { var accountId: String? }
            struct Item: Decodable, Sendable { var field: String; var fromString: String?; var toString: String? }
            struct History: Decodable, Sendable { var created: String; var author: Author?; var items: [Item] }
            var histories: [History]
        }
        /// Stays the same when the issue moves to another project.
        var id: String?
        var key: String
        var fields: Fields
        var changelog: Changelog?
    }

    private struct Problem: Decodable { var errorMessages: [String]? }

    func account() throws -> JiraAccount? {
        guard let data = try secrets.read() else { return nil }
        return try? JSONDecoder().decode(JiraAccount.self, from: data)
    }

    func myself(as account: JiraAccount) async throws -> Person {
        try await get(Person.self, "myself", as: account)
    }

    /// Every issue that matches, newest first. Throws rather than return part of the list.
    func search(_ jql: String, fields: [String], expand: String? = nil, as account: JiraAccount) async throws -> [Issue] {
        struct Page: Decodable { var issues: [Issue]; var nextPageToken: String?; var isLast: Bool? }
        var issues: [Issue] = [], token: String?
        repeat {
            var body: [String: Any] = ["jql": jql, "maxResults": 100, "fields": fields]
            if let expand { body["expand"] = expand }
            if let token { body["nextPageToken"] = token }
            let page = try await get(Page.self, "search/jql", posting: JSONSerialization.data(withJSONObject: body), as: account)
            issues += page.issues
            if issues.count > CheckFailure.mostItems { throw CheckFailure.tooMany }
            guard let next = page.nextPageToken, page.isLast != true else { return issues }
            guard next != token else { throw CheckFailure("Jira’s answer couldn’t be read. Redcar will try again.") }
            token = next
        } while true
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, posting body: Data? = nil, as account: JiraAccount) async throws -> T {
        var request = URLRequest(url: account.site.appending(path: "rest/api/3/\(path)"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Basic " + Data("\(account.email):\(account.token)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await http.send(request)
        } catch let error as URLError where error.code == .cannotFindHost {
            throw CheckFailure("Couldn’t find \(account.site.host() ?? "Jira"). Check the site name and your connection.", isOffline: true)
        } catch {
            try Task.checkCancellation()
            throw CheckFailure("Couldn’t reach Jira. Redcar will keep trying.", isOffline: true)
        }
        // With a bad token Jira may answer as if nobody had asked, which looks like an empty list.
        let login = response.value(forHTTPHeaderField: "X-Seraph-LoginReason") ?? ""
        if response.statusCode == 401 || login.contains("AUTHENTICATED_FAILED") || login.contains("AUTHENTICATION_DENIED") {
            throw CheckFailure(Self.rejected)
        }
        switch response.statusCode {
        case 200..<300:
            guard let value = try? JSONDecoder().decode(type, from: data) else {
                throw CheckFailure("Jira’s answer couldn’t be read. Redcar will try again.")
            }
            return value
        case 400:
            let reason = (try? JSONDecoder().decode(Problem.self, from: data))?.errorMessages?.first ?? "unknown reason"
            throw CheckFailure("Jira didn’t understand this search: \(PromptTemplate.oneLine(reason, limit: 200))")
        case 403: throw CheckFailure("Your Jira account isn’t allowed to do this. Ask whoever runs your Jira.")
        case 404, 300..<400: throw CheckFailure("There is no Jira at \(account.site.host() ?? "that address"). Sign in again with the right site.")
        case 429:
            let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 300
            throw CheckFailure("Jira asked Redcar to slow down. It will try again soon.", retryAfter: min(max(wait, 0), 3600))
        default: throw CheckFailure("Jira is having trouble. Redcar will keep trying.")
        }
    }
}

extension JiraClient: ItemSource {
    func matches(_ queries: [String]) async -> [String: Result<FoundList, CheckFailure>] {
        let account: JiraAccount
        do {
            guard let saved = try self.account() else { throw CheckFailure(Self.signedOut) }
            account = saved
        } catch {
            return Dictionary(uniqueKeysWithValues: Set(queries).map { ($0, .failure(CheckFailure(error))) })
        }
        return await withTaskGroup { group in
            for query in Set(queries) {
                group.addTask {
                    do {
                        let issues = try await search(Self.stableOrder(query), fields: ["summary", "status", "reporter"], as: account)
                        let list = FoundList(items: issues.map { Self.item($0, site: account.site) }, account: "\(account.email) at \(account.site.absoluteString)")
                        return (query, Result<FoundList, CheckFailure>.success(list))
                    } catch {
                        return (query, .failure(CheckFailure(error)))
                    }
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    func addingDetails(to items: [FoundItem]) async throws -> [FoundItem] {
        guard !items.isEmpty else { return [] }
        guard let account = try account() else { throw CheckFailure(Self.signedOut) }
        var found: [String: Issue.Fields] = [:]
        for start in stride(from: 0, to: items.count, by: 100) {
            let keys = items[start..<min(start + 100, items.count)].map { "\"\($0.id)\"" }.joined(separator: ", ")
            for issue in try await search("key in (\(keys))", fields: ["description", "project", "components", "labels", "parent", "issuetype"], as: account) {
                found[issue.key] = issue.fields
            }
        }
        return items.map { item in
            var item = item
            guard let fields = found[item.id] else { return item }
            item.fields.merge(fields.hints) { $1 }
            item.fields["details"] = fields.description?.text.shortened()
            return item
        }
    }

    private static func item(_ issue: Issue, site: URL) -> FoundItem {
        var fields = ["key": issue.key]
        fields["author"] = issue.fields.reporter?.displayName
        fields["number"] = issue.key.split(separator: "-").last.map(String.init)
        return FoundItem(
            id: issue.key, title: issue.fields.summary ?? issue.key, url: site.appending(path: "browse/\(issue.key)"),
            fields: fields, summary: issue.fields.status.map { "\(issue.key) is \($0.name)" } ?? issue.key,
            remoteID: issue.id ?? ""
        )
    }

    /// Creation dates never change, so issues can't slip from one page to another while Redcar reads.
    static func stableOrder(_ jql: String) -> String {
        var quote: Character?
        var end = jql.endIndex, i = jql.startIndex
        while i < jql.endIndex {
            let character = jql[i]
            if character == "\\", quote != nil {
                i = jql.index(after: i)
                if i == jql.endIndex { break }
            } else if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if jql[i...].prefixMatch(of: /(?i)order\s+by\s/) != nil, i == jql.startIndex || jql[jql.index(before: i)].isWhitespace || jql[jql.index(before: i)] == ")" {
                end = i
                break
            }
            i = jql.index(after: i)
        }
        return jql[..<end].trimmingCharacters(in: .whitespacesAndNewlines) + " ORDER BY created DESC"
    }
}

/// Atlassian's document format, as plain text. Anything unknown is read through to its contents.
struct RichText: Decodable, Sendable {
    var text: String

    private struct Node: Decodable {
        struct Attributes: Decodable {
            var text: String?
            var url: String?
            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                text = try? values.decode(String.self, forKey: .text)
                url = try? values.decode(String.self, forKey: .url)
            }
            private enum CodingKeys: CodingKey { case text, url }
        }
        var type: String
        var text: String?
        var content: [Node]?
        var attrs: Attributes?

        var plain: String {
            let inside = (content ?? []).map(\.plain).joined()
            return switch type {
            case "text": text ?? ""
            case "hardBreak": "\n"
            case "mention", "emoji", "status": attrs?.text ?? ""
            case "inlineCard", "blockCard", "embedCard": attrs?.url ?? ""
            case "paragraph", "heading", "codeBlock", "tableRow": inside + "\n"
            case "listItem": "- " + inside
            case "tableCell", "tableHeader": inside.trimmingCharacters(in: .newlines) + "  "
            default: inside
            }
        }
    }

    init(from decoder: any Decoder) throws {
        if let plain = try? decoder.singleValueContainer().decode(String.self) {
            text = plain
        } else {
            text = (try? Node(from: decoder))?.plain.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }
}
#endif
