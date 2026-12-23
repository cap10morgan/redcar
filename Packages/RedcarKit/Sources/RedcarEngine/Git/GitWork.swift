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
    /// The repositories this is a checkout of, origin's first: `owner/name` on github.com, and `host/owner/name` elsewhere.
    func repositories(at path: String) async -> [String]
    /// What GitHub calls origin's repository now. Git goes on using an old name after a rename.
    /// Nil if GitHub can't say, or if it is somewhere else.
    func currentRepository(at path: String) async -> String?
    /// A peer folder `<repo>-<name>` on a new branch `redcar/<name>` from the freshly fetched default branch.
    func makeWorktree(for project: Project, name: String) async throws -> Worktree
    /// Removes one that `makeWorktree` made, whatever is checked out there by now. Throws, and removes nothing,
    /// if there is uncommitted or unpushed work. Returns what a person should know about what was kept, if anything was.
    func removeWorktree(_ worktree: Worktree, project: String) async throws -> String?
    /// What the folder itself has Claude Code run without asking. With `changedOnly`, just what its branch
    /// adds to or changes from the default branch.
    func runnableFiles(in folder: String, changedOnly: Bool) async -> [RunnableFile]
    func changeCount(at path: String) async -> Agent.ChangeCount?
    /// What exists only here. Nil if there is no git repository. Throws when git can't tell.
    func unpushed(_ question: UnpushedQuestion, tell: @escaping @Sendable (UnpushedNews) -> Void) async throws -> Agent.Unpushed?
    /// How many repositories inside the folder have work that is nowhere else. Slow.
    func repositoriesWithWork(in path: String) async throws -> Int
    func folderToWatch(for path: String) async -> WatchedFolder
    /// Every branch of the repository that keeps its data in `folder`, and the commit it is at.
    func refs(in folder: String) async -> [String: String]?
    func changes(at path: String, scope: Changes.Scope) async throws -> Changes
    func shipPlan(for agent: Agent) async throws -> ShipPlan
    /// These do what the person saw in `plan`. They throw if anything about it has changed.
    func commit(at path: String, message: String, asShown plan: ShipPlan) async throws
    func push(at path: String, asShown plan: ShipPlan) async throws
    func openPullRequest(at path: String, title: String, body: String, draft: Bool, asShown plan: ShipPlan) async throws -> Agent.PullRequest
    /// Pull requests for several branches in as few calls as possible, keyed by branch.
    func pullRequests(project: String, branches: [String]) async -> [String: Agent.PullRequest]
    /// The branch checked out there, if it was begun after `date` and as new work: not to look at one that was on a
    /// remote already.
    func ownBranch(at path: String, since date: Date) async -> String?
    func searchFiles(in folder: String, query: String) async throws -> [String]
    func slashCommands(in folder: String) async -> [SlashCommand]
}
#endif
