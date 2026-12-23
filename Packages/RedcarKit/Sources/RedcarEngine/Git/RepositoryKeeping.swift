#if os(macOS)
import Foundation
import RedcarModel

/// GitHub's repositories, and which of them are on this Mac. Names are `owner/name` on github.com.
///
/// What goes wrong is a `HostError` for the person, or a `CheckFailure` with `isOffline` if nobody answered and it is
/// worth trying again in a moment.
protocol RepositoryKeeping: Sendable {
    /// The clones directly inside these folders. Worktrees of a clone don't count, and neither do submodules.
    func clones(in folders: [String]) async -> [LocalClone]
    /// What the user's GitHub account owns or was given access to, the most recently changed first. Kept for a few
    /// minutes, so it may be asked for often.
    func reachable() async throws -> [Repository]
    /// Throws a `HostError` if there is no such repository or the account can't see it.
    func facts(_ name: String) async throws -> RepositoryFacts
    /// How many pull requests mention `text`, such as a ticket's key, by repository. Empty if GitHub can't say.
    func mentioning(_ text: String) async -> [String: Int]
    /// The titles of the pull requests that the user last had to do with, newest first, by repository. Empty if
    /// GitHub can't say.
    func recentWork() async -> [String: [String]]
    /// Clones into a new folder directly inside `folder` and returns its path. Never writes to a folder that is
    /// already there. Leaves nothing behind when it fails or is cancelled.
    func clone(_ name: String, into folder: String) async throws -> String
}

struct LocalClone: Hashable, Sendable {
    var path: String
    /// Those of its remotes, origin first, as `GitWorking.repositories(at:)` names them.
    var repositories: [String]
}

struct RepositoryFacts: Hashable, Sendable {
    /// What GitHub calls it now, which differs after a rename.
    var name: String
    var about: String
    /// Whether the user was given access, which seeing a public repository doesn't take. Redcar clones only these
    /// without asking: anyone can write the name of any other into a ticket.
    var isTheUsers: Bool
}
#endif
