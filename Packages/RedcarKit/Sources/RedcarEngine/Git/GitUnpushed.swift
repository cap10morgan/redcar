#if os(macOS)
import Foundation
import RedcarModel

extension GitWorker {
    /// What the folder at `path` has that no remote has: files that aren't committed, and commits that aren't
    /// pushed. `branch` counts too when something else is checked out. Nil if this isn't a git repository.
    /// Throws when git can't tell, which must never be taken for "everything is pushed".
    public func unpushed(at path: String, branch: String?) async throws -> Agent.Unpushed? {
        guard FileManager.default.fileExists(atPath: path), let top = try await git(path).topLevel() else { return nil }
        let git = git(top)
        let files = try await git.status().count
        let hasRemote = try await !git.text(["remote"]).isEmpty
        var tips = await git.commit("HEAD") == nil ? [] : ["HEAD"]
        if let branch { tips += await git.existing(["refs/heads/" + branch]) }
        guard !tips.isEmpty else { return .init(files: files, commits: 0, hasRemote: hasRemote) }

        let base = await git.base()
        // Without a remote, what is new is what the main branch doesn't have.
        guard hasRemote else {
            return .init(files: files, commits: try await git.countCommits(on: tips, notOn: base.map { [$0.ref] } ?? []), hasRemote: false)
        }
        var pushed = ["--remotes"]
        var commits = try await git.countCommits(on: tips, notOn: pushed)
        // Git keeps no record of some places a branch can come from, such as a pull request from a fork.
        if commits > 0, let branch = await git.currentBranch(), let head = await heads.head(of: branch, in: git) {
            pushed.append(head)
            commits = try await git.countCommits(on: tips, notOn: pushed)
        }
        // Merged by squashing: the same work is on the default branch in another commit.
        if commits > 0, let base, base.ref.hasPrefix("refs/remotes/") {
            var left: [String] = []
            for tip in tips {
                let count = try await git.countCommits(on: [tip], notOn: pushed)
                if count > 0, await !isSquashed(tip, into: base.ref, in: git) { left.append(tip) }
            }
            commits = left.isEmpty ? 0 : try await git.countCommits(on: left, notOn: pushed)
        }
        return .init(files: files, commits: commits, hasRemote: true)
    }

    /// The folders in which something changes when `unpushed` does: the checkout, and git's own if that is elsewhere.
    public func foldersToWatch(for path: String) async -> [String] {
        guard let shared = try? await git(path).text(["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return [] }
        return [path.realPath, shared.realPath]
    }
}

private extension Git {
    func countCommits(on tips: [String], notOn others: [String]) async throws -> Int {
        Int(try await text(["rev-list", "--count"] + tips + ["--not"] + others)) ?? 0
    }
}

/// Where branches are on remotes that git doesn't keep track of by itself. Asking takes the network, and the
/// same question comes up each time an agent saves a file.
actor RemoteHeads {
    private var known: [String: (head: String?, at: ContinuousClock.Instant)] = [:]

    /// The commit that `branch`'s own remote has it at. Nil if git keeps track of that, or if nobody knows.
    func head(of branch: String, in git: Git) async -> String? {
        func setting(_ name: String) async -> String? { try? await git.text(["config", "--get", "branch.\(branch).\(name)"]) }
        guard let remote = await setting("remote"), let ref = await setting("merge"), remote != "." else { return nil }
        let refspecs = ((try? await git.text(["config", "--get-all", "remote.\(remote).fetch"])) ?? "").split(separator: "\n")
        guard !(ref.hasPrefix("refs/heads/") && refspecs.contains { $0.contains("refs/heads/*:") }) else { return nil }
        let key = [git.folder, remote, ref].joined(separator: "\0")
        if let known = known[key], known.at.duration(to: .now) < .seconds(60) { return known.head }
        let listed = try? await git.text(["ls-remote", "--", remote, ref])
        var head = listed?.split(separator: "\n").first { $0.hasSuffix("\t" + ref) }?.split(separator: "\t").first.map(String.init)
        // Git can only leave out commits that are here.
        if let found = head, await git.commit(found) == nil { head = nil }
        known[key] = (head, .now)
        return head
    }
}
#endif
