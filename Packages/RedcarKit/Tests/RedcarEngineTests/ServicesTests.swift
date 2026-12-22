#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

@Suite struct ServicesTests {
    private func services(claude: [String: Shell.Output] = [:], gh: Shell.Output = .printed("sam\n"), http: StubHTTP = StubHTTP { _ in .init(status: 401) }, secrets: StubSecrets = StubSecrets()) -> Services {
        Services(
            run: { command, arguments in
                guard let output = claude[arguments.joined(separator: " ")] else { throw HostError("“\(command)” took too long and was stopped.") }
                return output
            },
            find: { claude.isEmpty ? nil : $0 == "claude" ? "/opt/bin/claude" : $0 },
            github: GitHubClient { _, _ in gh }, jira: JiraClient(http: http, secrets: secrets)
        )
    }

    private static let person = #"{"accountId":"1","displayName":"Sam Doe"}"#

    @Test func everythingReady() async throws {
        let services = services(
            claude: ["--version": .printed("2.1.352 (Claude Code)\n"), "auth status": .printed(#"{"loggedIn":true}"#)],
            http: StubHTTP { _ in .init(body: Self.person) }, secrets: try .signedIn()
        )
        #expect(await services.check(claudePath: "") == [
            ServiceStatus(service: .claude, condition: .ready(account: "2.1.352"), location: "/opt/bin/claude"),
            ServiceStatus(service: .github, condition: .ready(account: "sam")),
            ServiceStatus(service: .jira, condition: .ready(account: "Sam Doe")),
        ])
    }

    @Test func nothingReady() async {
        let statuses = await services(gh: .printed("", error: "please run: gh auth login", status: 4)).check(claudePath: "")
        for status in statuses {
            guard case .needsSetup(let words) = status.condition else { Issue.record("\(status) should need setup"); continue }
            #expect(!words.isEmpty)
        }
    }

    @Test func claudeSignedOutOrTooOldToSay() async {
        let version = Shell.Output.printed("2.1.352 (Claude Code)")
        let signedOut = await services(claude: ["--version": version, "auth status": .printed(#"{"loggedIn":false}"#, status: 1)]).check(claudePath: "")
        #expect(signedOut[0].condition == .needsSetup("Run “claude” in Terminal and sign in."))
        let old = await services(claude: ["--version": version, "auth status": .printed("", error: "unknown command", status: 1)]).check(claudePath: "")
        #expect(old[0].condition == .ready(account: "2.1.352"))
    }

    @Test func aMissingClaudeComesWithWhatHelps() async {
        let version = ["--version": Shell.Output.printed("2.1.352 (Claude Code)")]
        func claude(_ path: String, _ claude: [String: Shell.Output]) async -> ServiceStatus { await services(claude: claude).check(claudePath: path)[0] }
        #expect(await claude("", [:]).remedy == .install)
        #expect(await claude("/opt/old/claude", [:]).remedy == .choosePath)
        // Something is there, but it isn't Claude Code.
        #expect(await claude("/bin/ls", ["--version": .printed("", error: "illegal option", status: 1)]).remedy == .choosePath)
        #expect(await claude("/opt/new/claude", version) == ServiceStatus(service: .claude, condition: .ready(account: "2.1.352"), location: "/opt/new/claude"))
        let signedOut = await claude("", version.merging(["auth status": .printed(#"{"loggedIn":false}"#, status: 1)]) { $1 })
        #expect(signedOut.remedy == nil && signedOut.location == "/opt/bin/claude")
        // It is there, so installing it again wouldn't help.
        let stuck = await claude("", ["auth status": .printed("{}")])
        #expect(stuck.remedy == nil && stuck.location == "/opt/bin/claude")
    }

    @Test func offlineIsAProblemNotASetup() async {
        let statuses = await services(gh: .printed("", error: "connection refused", status: 1)).check(claudePath: "")
        #expect(statuses[1].condition == .problem("Couldn’t reach GitHub. Redcar will keep trying."))
    }

    // MARK: Jira

    @Test func savesTheLoginOnlyOnceItWorks() async throws {
        let secrets = StubSecrets()
        await #expect(throws: HostError.self) {
            try await services(secrets: secrets).signInToJira(site: "acme", email: "me@example.com", token: "bad")
        }
        #expect(secrets.read() == nil)

        let http = StubHTTP { _ in .init(body: Self.person) }
        let services = services(http: http, secrets: secrets)
        try await services.signInToJira(site: "acme", email: " me@example.com ", token: " good\n")
        #expect(http.requests.first?.url?.absoluteString == "https://acme.atlassian.net/rest/api/3/myself")
        #expect(try JiraClient(http: http, secrets: secrets).account() == JiraAccount(site: "acme", email: "me@example.com", token: "good"))
        try await services.signOutOfJira()
        #expect(secrets.read() == nil)
    }

    @Test(arguments: [("http://acme.atlassian.net", "me@example.com", "t"), ("acme", "me", "t"), ("acme", "me@example.com", " ")])
    func sendsNothingUntilItMakesSense(site: String, email: String, token: String) async {
        let http = StubHTTP { _ in .init(body: Self.person) }
        await #expect(throws: HostError.self) { try await services(http: http).signInToJira(site: site, email: email, token: token) }
        #expect(http.requests.isEmpty)
    }

    /// Uses the real login keychain, under a name of its own.
    @Test func keychainRoundTrip() throws {
        let item = KeychainItem(service: "io.github.cap10morgan.Redcar.tests.\(UUID().uuidString)", account: "test")
        defer { try? item.delete() }
        #expect(try item.read() == nil)
        try item.save(Data("one".utf8))
        try item.save(Data("two".utf8))
        #expect(try item.read() == Data("two".utf8))
        try item.delete()
        #expect(try item.read() == nil)
        try item.delete()
    }
}

@Suite struct ServicesClaudeTests {
    struct Answer: Decodable, Equatable { var ok: Bool }

    private func ask(_ output: Shell.Output) async throws -> Answer {
        try await ClaudeOneShot(claudePath: { "" }, run: { _, _, _, _ in output }).answer(Answer.self, prompt: "p", schema: "{}", quality: .quick)
    }

    @Test func asksWithoutToolsOrTraces() async throws {
        let seen = Mutex<(command: String, arguments: [String], input: Data)?>(nil)
        let claude = ClaudeOneShot(claudePath: { "/opt/claude" }, run: { command, arguments, input, _ in
            seen.withLock { $0 = (command, arguments, input) }
            return .printed(#"{"type":"result","is_error":false,"structured_output":{"ok":true}}"#)
        })
        #expect(try await claude.answer(Answer.self, instructions: "Judge.", prompt: "private text", schema: "{}", quality: .careful) == Answer(ok: true))
        let call = try #require(seen.withLock { $0 })
        #expect(call.command == "/opt/claude")
        #expect(call.input == Data("private text".utf8))
        #expect(!call.arguments.contains { $0.contains("private text") })
        #expect(call.arguments == ["-p", "--model", "sonnet", "--output-format", "json", "--json-schema", "{}", "--system-prompt", "Judge.", "--tools", "", "--safe-mode", "--strict-mcp-config", "--no-session-persistence", "--max-budget-usd", "0.30"])
    }

    @Test func readsPastOtherOutput() async throws {
        #expect(try await ask(.printed("[note] hi\n" + #"{"type":"result","is_error":false,"structured_output":{"ok":false}}"# + "\n")) == Answer(ok: false))
    }

    @Test(arguments: [
        (Shell.Output.printed(#"{"type":"result","is_error":true,"api_error":"no_credential","result":"Not logged in"}"#, status: 1), "isn’t signed in"),
        (.printed(#"{"type":"result","is_error":true,"api_error_status":429,"result":"You've hit your limit · resets 3pm"}"#, status: 1), "resets 3pm"),
        (.printed(#"{"type":"result","is_error":true,"subtype":"error_max_budget_usd"}"#, status: 1), "shorter"),
        (.printed(#"{"type":"result","is_error":true,"result":"Overloaded"}"#, status: 1), "Overloaded"),
        (.printed(#"{"type":"result","is_error":false,"structured_output":{"no":1}}"#), "couldn’t be read"),
        (.printed(#"{"type":"result","is_error":false,"result":"plain"}"#), "couldn’t be read"),
        (.printed("", error: "error: unknown option '--safe-mode'", status: 1), "claude update"),
        (.printed("", error: "boom", status: 1), "boom"),
    ])
    func saysWhatIsWrong(output: Shell.Output, words: String) async {
        let error = await #expect(throws: HostError.self) { try await ask(output) }
        #expect(error?.message.contains(words) == true)
    }

    @Test func missingClaudeSaysSo() async {
        let error = await #expect(throws: HostError.self) {
            try await ClaudeOneShot(claudePath: { "/nowhere/claude" }).answer(Answer.self, prompt: "", schema: "{}", quality: .quick)
        }
        #expect(error?.message.contains("Couldn’t find Claude Code") == true)
    }
}
#endif
