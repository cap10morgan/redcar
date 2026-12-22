#if os(macOS)
import Foundation
import RedcarModel

/// The default branch work starts from and goes back to.
struct GitBase: Sendable {
    /// `main`, as people say it.
    var name: String
    /// `refs/remotes/origin/main`, or a local branch when there is no remote one.
    var ref: String
}

/// One entry of `git worktree list`.
struct GitWorktreeEntry: Sendable {
    var path: String
    var branch: String?
    var head: String?
    var isBare = false
    /// Nil unless locked. May be empty: a reason is optional.
    var lockReason: String?
}

/// Facts about a repository.
extension Git {
    /// The folder at the top of this checkout. Nil if this isn't a git repository.
    func topLevel() async throws -> String? {
        let output = try await run(["rev-parse", "--show-toplevel"])
        if output.succeeded { return output.text.hasSuffix("\n") ? String(output.text.dropLast()) : output.text }
        if output.errorText.contains("not a git repository") { return nil }
        if output.errorText.contains("must be run in a work tree") {
            throw HostError("“\((folder as NSString).lastPathComponent)” holds git’s own data, not a checkout. Choose the folder with your files in it.")
        }
        throw HostError(output.errorText.tidiedOutput)
    }

    /// `origin`'s address as a push would use it. Nil if there is no `origin`.
    func remoteURL() async -> String? {
        try? await text(["remote", "get-url", "--push", "origin"]).firstLine(limit: 2_000)
    }

    /// Everywhere a push to origin would go: it can have several addresses. Nil if there is no `origin`.
    func shownRemote() async -> String? {
        try? await text(["remote", "get-url", "--push", "--all", "origin"]).split(separator: "\n").joined(separator: " and ").withoutCredentials
    }

    /// Finds out whether `branch` is on origin when git doesn't keep track of that by itself, as in a
    /// shallow or single-branch clone.
    func learnRemoteBranch(_ branch: String) async {
        let tracking = "refs/remotes/origin/" + branch
        let kept = ((try? await text(["config", "--get-all", "remote.origin.fetch"])) ?? "").split(separator: "\n")
        guard !kept.contains(where: { $0.hasSuffix("refs/heads/*:refs/remotes/origin/*") }), let sha = await remoteHead(of: branch), await commit(sha) != nil else { return }
        _ = try? await change(["update-ref", tracking, sha], timeout: .seconds(60))
    }

    /// The commit `branch` is at on origin itself. Nil if it isn't there or origin can't be reached.
    func remoteHead(of branch: String) async -> String? {
        guard await remoteURL() != nil else { return nil }
        let ref = "refs/heads/" + branch
        return try? await text(["ls-remote", "origin", ref]).split(separator: "\n").first { $0.hasSuffix("\t" + ref) }?.split(separator: "\t").first.map(String.init)
    }

    /// Nil when no branch is checked out. Works before the first commit too.
    func currentBranch() async -> String? {
        try? await text(["symbolic-ref", "--quiet", "--short", "HEAD"])
    }

    func commit(_ revision: String) async -> String? {
        try? await text(["rev-parse", "--verify", "--quiet", revision + "^{commit}"])
    }

    /// Nil only when the repository has no commits.
    func base() async -> GitBase? {
        let candidates = ["refs/remotes/origin/HEAD", "refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"]
        // Lists only the ones that exist, and leaves out an origin/HEAD whose branch is gone.
        let listed = (try? await text(["for-each-ref", "--format=%(refname) %(symref)"] + candidates)) ?? ""
        let found = listed.split(separator: "\n").reduce(into: [String: String]()) { found, line in
            let parts = line.split(separator: " ")
            if let name = parts.first { found[String(name)] = String(parts.last ?? name) }
        }
        for candidate in candidates {
            guard let ref = found[candidate] else { continue }
            return GitBase(name: ref.trimmingPrefix("refs/remotes/origin/").trimmingPrefix("refs/heads/").description, ref: ref)
        }
        // An unusual name and no remote: use whatever the main checkout is on.
        guard let main = try? await worktrees().first else { return nil }
        if let branch = main.branch, await commit("refs/heads/" + branch) != nil { return GitBase(name: branch, ref: "refs/heads/" + branch) }
        if let head = main.head, await commit(head) != nil { return GitBase(name: String(head.prefix(8)), ref: head) }
        return nil
    }

    /// Every checkout of this repository, the main one first.
    func worktrees() async throws -> [GitWorktreeEntry] {
        let fields = try await data(["worktree", "list", "--porcelain", "-z"]).split(separator: 0, omittingEmptySubsequences: false)
        var entries: [GitWorktreeEntry] = []
        for field in fields.map({ String(decoding: $0, as: UTF8.self) }) {
            let parts = field.split(separator: " ", maxSplits: 1)
            let value = parts.count > 1 ? String(parts[1]) : ""
            if parts.first == "worktree" {
                entries.append(GitWorktreeEntry(path: value))
            } else if let last = entries.indices.last {
                switch parts.first {
                case "HEAD": entries[last].head = value
                case "branch": entries[last].branch = String(value.trimmingPrefix("refs/heads/"))
                case "bare": entries[last].isBare = true
                case "locked": entries[last].lockReason = value
                default: break
                }
            }
        }
        return entries
    }

    /// Paths with uncommitted changes, untracked files included.
    func status() async throws -> [GitStatusEntry] {
        try await list(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames", "--ignore-submodules=none"]).compactMap { entry in
            entry.utf8.count > 3 ? GitStatusEntry(code: String(entry.prefix(2)), path: String(entry.dropFirst(3))) : nil
        }
    }

    /// How many commits on `revision` can't be reached from `others`.
    func countCommits(on revision: String, notOn others: [String]) async throws -> Int {
        Int(try await text(["rev-list", "--count", revision, "--not"] + others + ["--"])) ?? 0
    }

    /// Subjects of the commits on `revision` that aren't on `others`, newest first.
    func subjects(on revision: String, notOn others: [String]) async throws -> [String] {
        try await list(["log", "-z", "--format=%s", "--no-show-signature", "--no-color", "--max-count=200", revision, "--not"] + others + ["--"])
    }

    /// Those of `refs` that exist.
    func existing(_ refs: [String]) async -> [String] {
        ((try? await text(["for-each-ref", "--format=%(refname)"] + refs)) ?? "").split(separator: "\n").map(String.init).filter(refs.contains)
    }
}

struct GitStatusEntry: Sendable {
    var code: String
    var path: String
    var isUntracked: Bool { code == "??" }
    var isConflict: Bool { code.contains("U") || code == "AA" || code == "DD" }
}

extension String {
    /// The one true path of a file that exists, so that paths can be compared.
    var realPath: String {
        guard let resolved = realpath(self, nil) else { return self }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
#endif
