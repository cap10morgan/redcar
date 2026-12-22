#if os(macOS)
import Foundation
import RedcarModel

/// Whether Claude Code, `gh` and Jira are there and signed in.
public struct Services: ServiceChecking {
    typealias Runner = @Sendable (_ command: String, _ arguments: [String]) async throws -> Shell.Output

    private let run: Runner
    /// Where a command is, given its name or a path.
    private let find: @Sendable (String) async -> String?
    private let github: GitHubClient
    private let jira: JiraClient

    init(
        run: @escaping Runner = { try await Shell.run($0, $1, timeout: .seconds(20)) },
        find: @escaping @Sendable (String) async -> String? = { UserEnvironment.find($0, in: await UserEnvironment.shared.values) },
        github: GitHubClient = GitHubClient(), jira: JiraClient
    ) {
        self.run = run
        self.find = find
        self.github = github
        self.jira = jira
    }

    public func check(claudePath: String) async -> [ServiceStatus] {
        async let claude = checkClaude(claudePath)
        async let github = checkGitHub()
        async let jira = checkJira()
        return await [
            claude,
            ServiceStatus(service: .github, condition: github),
            ServiceStatus(service: .jira, condition: jira),
        ]
    }

    private func checkClaude(_ path: String) async -> ServiceStatus {
        guard let location = await find(path.isEmpty ? "claude" : path) else {
            return path.isEmpty
                ? ServiceStatus(service: .claude, condition: .needsSetup("Install Claude Code from claude.com/code, then check again."), remedy: .install)
                : ServiceStatus(service: .claude, condition: .needsSetup("There is no Claude Code at \(path). Clear the path to let Redcar find it."), remedy: .choosePath)
        }
        guard let version = try? await run(location, ["--version"]), version.succeeded,
              let number = version.text.split(whereSeparator: \.isWhitespace).first(where: { $0.first?.isNumber == true }) else {
            return path.isEmpty
                ? ServiceStatus(service: .claude, condition: .problem("Claude Code is installed but doesn’t start. Run “claude” in Terminal to see why."), location: location)
                : ServiceStatus(service: .claude, condition: .problem("What is at \(path) doesn’t start as Claude Code. Clear the path to let Redcar find it."), remedy: .choosePath)
        }
        // Older versions don't have this command; then the first agent will find out.
        var isSignedOut = false
        if let status = try? await run(location, ["auth", "status"]),
           let answer = try? JSONSerialization.jsonObject(with: status.stdout) as? [String: Any] {
            isSignedOut = answer["loggedIn"] as? Bool == false
        }
        return ServiceStatus(service: .claude, condition: isSignedOut ? .needsSetup("Run “claude” in Terminal and sign in.") : .ready(account: String(number)), location: location)
    }

    private func checkGitHub() async -> ServiceStatus.Condition {
        do {
            return .ready(account: try await github.login())
        } catch {
            return Self.condition(CheckFailure(error), setup: [GitHubClient.notInstalled, GitHubClient.signedOut, GitHubClient.failure("HTTP 401").message])
        }
    }

    private func checkJira() async -> ServiceStatus.Condition {
        do {
            guard let account = try jira.account() else { return .needsSetup("Sign in with your Jira site, email and an API token.") }
            return .ready(account: try await jira.myself(as: account).displayName)
        } catch {
            return Self.condition(CheckFailure(error), setup: [JiraClient.rejected])
        }
    }

    private static func condition(_ failure: CheckFailure, setup: [String]) -> ServiceStatus.Condition {
        setup.contains(failure.message) ? .needsSetup(failure.message) : .problem(failure.message)
    }

    public func signInToJira(site: String, email: String, token: String) async throws {
        let account = try JiraAccount(site: site, email: email, token: token)
        do {
            _ = try await jira.myself(as: account)
        } catch let failure as CheckFailure {
            guard failure.message != JiraClient.rejected else {
                throw HostError("Jira didn’t accept that email and token. Use the email you sign in to Jira with, and a classic API token, not one with scopes.")
            }
            throw HostError(failure.message.replacing(" Redcar will keep trying.", with: " Try again in a moment."))
        }
        try jira.secrets.save(JSONEncoder().encode(account))
    }

    public func signOutOfJira() async throws {
        try jira.secrets.delete()
    }
}
#endif
