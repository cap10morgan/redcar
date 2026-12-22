#if os(macOS)
import Foundation
import RedcarModel

/// Everything Redcar does with git and `gh`. The work itself is in the `Git…` files beside this one.
public struct GitWorker: GitWorking {
    let environment: [String: String]
    let turns = GitTurns()
    let fileLists = FileLists()
    let memory: RemoteMemory

    /// `environment` is added to the user's own for every command. `memory` is where to keep what remotes
    /// said, and `pause` how long to leave them alone after asking.
    public init(environment: [String: String] = [:], memory: URL? = nil, pause: Duration = .seconds(30)) {
        self.environment = environment
        self.memory = RemoteMemory(file: memory, pause: pause)
    }

    func git(_ folder: String) -> Git { Git(folder: folder, environment: environment) }

    /// The checkout at `path`, or an error in words if there isn't one.
    func checkout(_ path: String) async throws -> Git {
        let git = git(path)
        guard let top = try await git.topLevel() else {
            throw HostError("“\((path as NSString).lastPathComponent)” isn't a git repository.")
        }
        return git.at(top)
    }

    public func project(at path: String) async throws -> Project {
        let typed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { throw HostError("Choose a folder.") }
        let expanded = (typed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw HostError("Give the folder's full path, starting with / or ~.") }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isFolder) else {
            throw HostError("There is no folder at “\(typed)”.")
        }
        guard isFolder.boolValue else { throw HostError("“\(typed)” is a file. Choose a folder.") }
        let folder = expanded.realPath
        guard FileManager.default.isReadableFile(atPath: folder), FileManager.default.isExecutableFile(atPath: folder) else {
            throw HostError("Redcar isn't allowed to open “\(typed)”.")
        }
        let git = git(folder)
        guard let top = try await git.topLevel() else { return Project(path: folder, isGitRepository: false) }
        return Project(path: await mainCheckout(git.at(top)), isGitRepository: true)
    }

    /// The main checkout when `git` is in a linked worktree, and otherwise where it already is.
    private func mainCheckout(_ git: Git) async -> String {
        // `worktree list` gives a wrong path for a submodule, so ask only when this is a linked worktree.
        guard let own = try? await git.text(["rev-parse", "--absolute-git-dir"]),
              let shared = try? await git.text(["rev-parse", "--path-format=absolute", "--git-common-dir"]),
              own.realPath != shared.realPath,
              let main = try? await git.worktrees().first, !main.isBare,
              let top = try? await git.at(main.path).topLevel() else { return git.folder }
        return top
    }
}
#endif
