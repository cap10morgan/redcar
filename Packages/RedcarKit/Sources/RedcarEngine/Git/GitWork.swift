#if os(macOS)
import Foundation
import RedcarModel

public struct Worktree: Hashable, Sendable {
    public var path: String
    public var branch: String
    public init(path: String, branch: String) {
        self.path = path
        self.branch = branch
    }
}

/// Everything Redcar does with git and `gh` in a project folder.
public protocol GitWorking: Sendable {
    func project(at path: String) async throws -> Project
    /// The GitHub repositories this is a checkout of, as `owner/name`, origin's first.
    func repositories(at path: String) async -> [String]
    /// A peer folder `<repo>-<name>` on a new branch `redcar/<name>` from the freshly fetched default branch.
    func makeWorktree(for project: Project, name: String) async throws -> Worktree
    /// Throws, and removes nothing, if there is uncommitted or unpushed work.
    func removeWorktree(at path: String, project: String) async throws
    func changeCount(at path: String) async -> Agent.ChangeCount?
    func changes(at path: String, scope: Changes.Scope) async throws -> Changes
    func shipPlan(for agent: Agent) async throws -> ShipPlan
    func commit(at path: String, message: String) async throws
    func push(at path: String) async throws
    func openPullRequest(at path: String, title: String, body: String, draft: Bool) async throws -> Agent.PullRequest
    /// Pull requests for several branches in as few calls as possible, keyed by branch.
    func pullRequests(project: String, branches: [String]) async -> [String: Agent.PullRequest]
    func searchFiles(in folder: String, query: String) async throws -> [String]
    func slashCommands(in folder: String) async -> [SlashCommand]
}
#endif
