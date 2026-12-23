#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct JiraClientTests {
    // MARK: Where the token goes

    @Test(arguments: [
        ("acme", "https://acme.atlassian.net"),
        (" Acme.atlassian.net ", "https://acme.atlassian.net"),
        ("https://acme.atlassian.net/jira/software/projects/AB/boards/1?x=y", "https://acme.atlassian.net"),
        ("jira.acme.com", "https://jira.acme.com"),
        ("https://jira.acme.com:8443/", "https://jira.acme.com:8443"),
    ])
    func acceptsANameOrAnAddress(typed: String, address: String) throws {
        #expect(try JiraAccount.address(from: typed).absoluteString == address)
    }

    @Test(arguments: ["", "  ", "http://acme.atlassian.net", "ftp://acme", "https://acme.atlassian.net@evil.example", "me:pw@acme", "not a site", "acme_corp", "https://", "аcme", "javascript:alert(1)", "-acme"])
    func refusesAnythingUnclear(typed: String) {
        #expect(throws: HostError.self) { try JiraAccount.address(from: typed) }
    }

    @Test func requestsGoOnlyToTheSiteWithTheTokenInAHeader() async throws {
        let http = StubHTTP { _ in .init(body: #"{"issues":[],"isLast":true}"#) }
        let client = JiraClient(http: http, secrets: try StubSecrets.signedIn())
        _ = await client.matches(["project = AB"])
        let request = try #require(http.requests.first)
        #expect(request.url?.absoluteString == "https://acme.atlassian.net/rest/api/3/search/jql")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("me@example.com:secret-token".utf8).base64EncodedString())
        #expect(!String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("secret-token"))
    }

    // MARK: Searching

    @Test func readsEveryPage() async throws {
        let http = StubHTTP { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            return body.contains("page2")
                ? .init(body: #"{"issues":[{"key":"AB-1","fields":{"summary":"Old","status":{"name":"In Progress"}}}],"isLast":true}"#)
                : .init(body: #"{"issues":[{"key":"AB-2","fields":{"summary":"New","reporter":{"displayName":"Sam"},"status":{"name":"In Progress"}}}],"nextPageToken":"page2","isLast":false}"#)
        }
        let result = await JiraClient(http: http, secrets: try StubSecrets.signedIn()).matches(["q"])
        let items = try #require(try result["q"]?.get().items)
        #expect(items.map(\.id) == ["AB-2", "AB-1"])
        #expect(items[0].summary == "AB-2 is In Progress")
        #expect(items[0].url?.absoluteString == "https://acme.atlassian.net/browse/AB-2")
        #expect(items[0].fields == ["key": "AB-2", "number": "2", "author": "Sam"])
    }

    @Test func anIssueIsRememberedByItsNumberNotItsKey() async throws {
        let http = StubHTTP { _ in .init(body: #"{"issues":[{"id":"10017","key":"AB-2","fields":{}}],"isLast":true}"#) }
        let list = try #require(try await JiraClient(http: http, secrets: try StubSecrets.signedIn()).matches(["q"])["q"]?.get())
        #expect(list.items.map(\.lastingID) == ["10017"] && list.items.map(\.id) == ["AB-2"])
        #expect(list.account == "me@example.com at https://acme.atlassian.net")
    }

    @Test func aFailedSecondPageFailsTheWholeList() async throws {
        let http = StubHTTP { request in
            String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("page2")
                ? .init(status: 503) : .init(body: #"{"issues":[{"key":"AB-2","fields":{}}],"nextPageToken":"page2"}"#)
        }
        let result = await JiraClient(http: http, secrets: try StubSecrets.signedIn()).matches(["q"])
        #expect(throws: CheckFailure.self) { try result["q"]?.get().items }
    }

    @Test func aListWithoutEndIsTooMany() async throws {
        let issues = (0..<100).map { #"{"key":"AB-\#($0)","fields":{}}"# }.joined(separator: ",")
        let http = StubHTTP { _ in .init(body: #"{"issues":[\#(issues)],"nextPageToken":"\#(UUID().uuidString)"}"#) }
        let result = await JiraClient(http: http, secrets: try StubSecrets.signedIn()).matches(["q"])
        #expect(result["q"] == .failure(.tooMany))
        #expect(http.requests.count == 11)
    }

    @Test(arguments: [
        ("project = AB", "project = AB ORDER BY created DESC"),
        ("project = AB order  by updated", "project = AB ORDER BY created DESC"),
        (#"summary ~ "in order by date" AND (a = b)ORDER BY x"#, #"summary ~ "in order by date" AND (a = b) ORDER BY created DESC"#),
        (#"summary ~ "say \"hi\" order by x""#, #"summary ~ "say \"hi\" order by x" ORDER BY created DESC"#),
        ("reorder by = 1", "reorder by = 1 ORDER BY created DESC"),
    ])
    func alwaysReadsInAnOrderThatHoldsStill(typed: String, sent: String) {
        #expect(JiraClient.stableOrder(typed) == sent)
    }

    @Test(arguments: [
        (StubHTTP.Answer(status: 401), "no longer accepts"),
        (.init(body: #"{"issues":[]}"#, headers: ["X-Seraph-LoginReason": "AUTHENTICATED_FAILED"]), "no longer accepts"),
        (.init(status: 400, body: #"{"errorMessages":["Field 'x' does not exist."]}"#), "Field 'x' does not exist."),
        (.init(status: 302), "no Jira at acme.atlassian.net"),
        (.init(status: 500), "trouble"),
        (.init(body: "<html>"), "couldn’t be read"),
    ])
    func saysWhatIsWrong(answer: StubHTTP.Answer, words: String) async throws {
        let result = await JiraClient(http: StubHTTP { _ in answer }, secrets: try StubSecrets.signedIn()).matches(["q"])
        guard case .failure(let failure) = result["q"] else { Issue.record("Should have failed"); return }
        #expect(failure.message.contains(words))
    }

    @Test func respectsRetryAfterAndSignedOut() async throws {
        let slow = JiraClient(http: StubHTTP { _ in .init(status: 429, headers: ["Retry-After": "120"]) }, secrets: try StubSecrets.signedIn())
        guard case .failure(let failure) = await slow.matches(["q"])["q"] else { Issue.record("Should have failed"); return }
        #expect(failure.retryAfter == 120)
        let http = StubHTTP { _ in .init() }
        #expect(await JiraClient(http: http, secrets: StubSecrets()).matches(["q"])["q"] == .failure(CheckFailure(JiraClient.signedOut)))
        #expect(http.requests.isEmpty)
    }

    @Test func readsDescriptionsAsText() async throws {
        let http = StubHTTP { _ in .init(body: """
        {"isLast":true,"issues":[{"key":"AB-1","fields":{"description":{"type":"doc","version":1,"content":[
          {"type":"heading","content":[{"type":"text","text":"Why"}]},
          {"type":"paragraph","content":[{"type":"text","text":"Ask "},{"type":"mention","attrs":{"text":"@Sam","id":"1"}},{"type":"hardBreak"},{"type":"inlineCard","attrs":{"url":"https://example.com"}}]},
          {"type":"bulletList","content":[{"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"One"}]}]}]},
          {"type":"somethingNew","attrs":{"text":5},"content":[{"type":"text","text":"Still here"}]}]}}},
          {"key":"AB-2","fields":{"description":null}}]}
        """) }
        let items = [FoundItem(id: "AB-1", title: "", summary: ""), FoundItem(id: "AB-2", title: "", summary: "")]
        let detailed = try await JiraClient(http: http, secrets: try StubSecrets.signedIn()).addingDetails(to: items)
        #expect(detailed[0].fields["details"] == "Why\nAsk @Sam\nhttps://example.com\n- One\nStill here")
        #expect(detailed[1].fields["details"] == nil)
    }

    @Test func readsWhatTellsTheProject() async throws {
        let http = StubHTTP { _ in .init(body: """
        {"isLast":true,"issues":[
          {"key":"SHOP-148","fields":{"description":"Slow","project":{"id":"1","key":"SHOP","name":"Corner shop"},"components":[{"name":"Checkout"},{"id":"no name"},{"name":"Pay\\nments"}],
            "labels":["web","ios"],"parent":{"id":"2","key":"SHOP-100","fields":{"summary":"Faster checkout"}},"issuetype":{"name":"Bug"}}},
          {"key":"SHOP-149","fields":{"description":"Odd","project":"SHOP","components":{"name":"x"},"labels":[5,"web",null],"parent":{"key":"SHOP-100"},"issuetype":{"name":7}}},
          {"key":"SHOP-150","fields":{"project":{"key":"SHOP"},"components":[],"labels":null,"parent":null}}]}
        """) }
        let items = [148, 149, 150, 151].map { FoundItem(id: "SHOP-\($0)", title: "", fields: ["key": "SHOP-\($0)"], summary: "") }
        let detailed = try await JiraClient(http: http, secrets: try StubSecrets.signedIn()).addingDetails(to: items)
        #expect(detailed.map(\.fields) == [
            ["key": "SHOP-148", "details": "Slow", "project": "Corner shop (SHOP)", "components": "Checkout, Pay ments", "labels": "web, ios", "parent": "SHOP-100: Faster checkout", "type": "Bug"],
            ["key": "SHOP-149", "details": "Odd", "labels": "web", "parent": "SHOP-100"],
            ["key": "SHOP-150", "project": "SHOP"],
            ["key": "SHOP-151"],
        ])
        let body = try #require(try JSONSerialization.jsonObject(with: http.requests.first?.httpBody ?? Data()) as? [String: Any])
        #expect(Set(body["fields"] as? [String] ?? []) == ["description", "project", "components", "labels", "parent", "issuetype"])
        // They are for choosing the project; a prompt can't ask for them.
        #expect(PromptTemplate.prompt("{{project}} {{labels}}", for: detailed[0].event) == "{{project}} {{labels}}")
    }
}
#endif
