#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// Whether Redcar can tell what exists only on this Mac. A wrong "everything is pushed" is the worst answer.
@Suite struct GitUnpushedTests {
    private func worktree(_ box: GitSandbox) async throws -> Worktree { try await box.worker.makeWorktree(for: box.project, name: "x") }

    @Test func followsWorkFromEditToPush() async throws {
        let box = try await GitSandbox.hostile().makeShop()
        let tree = try await worktree(box)
        func now() async throws -> Agent.Unpushed? { try await box.worker.unpushed(at: tree.path, branch: tree.branch) }
        #expect(try await now() == .init(files: 0, commits: 0))
        try box.write("changed\n", to: "list.txt", in: tree.path)
        try box.write("new\n", to: "deep/new file.txt", in: tree.path)
        #expect(try await now() == .init(files: 2, commits: 0))
        try await box.commitAll("Work", in: tree.path)
        #expect(try await now() == .init(files: 0, commits: 1))
        try box.write("more\n", to: "list.txt", in: tree.path)
        #expect(try await now() == .init(files: 1, commits: 1))
        try await box.commitAll("More", in: tree.path)
        // As someone would in Terminal.
        try await box.git("push", "-q", "origin", "HEAD", in: tree.path)
        #expect(try await now() == .init(files: 0, commits: 0))
        try await box.git("commit", "-q", "--amend", "-m", "Better words", in: tree.path)
        #expect(try await now() == .init(files: 0, commits: 1), "an amended commit is new again")
    }

    @Test func aBranchPushedUnderAnotherNameOrToAnotherRemoteIsPushed() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        try box.write("x", to: "x", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try await box.git("init", "-q", "--bare", box.root + "/fork.git", in: box.root)
        try await box.git("remote", "add", "fork", box.root + "/fork.git")
        try await box.git("push", "-q", "fork", "HEAD:feature", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.isEmpty == true)
    }

    @Test func workLeftOnTheAgentsBranchCountsWhenAnotherIsCheckedOut() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        try box.write("x", to: "x", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try await box.git("checkout", "-q", "--detach", "origin/main", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch) == .init(files: 0, commits: 1))
        #expect(try await box.worker.unpushed(at: tree.path, branch: nil) == .init(files: 0, commits: 0))
    }

    @Test func aSquashedBranchIsNoLongerOnlyHere() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        for word in ["a", "b"] {
            try box.write(word, to: word, in: tree.path)
            try await box.commitAll(word, in: tree.path)
        }
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits == 2)
        try await box.git("merge", "-q", "--squash", tree.branch)
        try await box.git("commit", "-q", "-m", "Squashed")
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits == 2, "merged, but only here")
        try await box.git("push", "-q", "origin", "main")
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits == 0)
        try box.write("c", to: "c", in: tree.path)
        try await box.commitAll("After the merge", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits ?? 0 > 0)
    }

    /// `gh pr checkout` of a pull request from a fork leaves a branch that git has no record of on any remote.
    @Test func aPullRequestCheckedOutForReviewIsNotWorkOfOurs() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        try await box.git("clone", "-q", box.root + "/origin.git", box.root + "/other", in: box.root)
        try box.write("theirs", to: "theirs", in: box.root + "/other")
        try await box.commitAll("Theirs", in: box.root + "/other")
        try await box.git("push", "-q", "origin", "HEAD:refs/pull/7/head", in: box.root + "/other")
        try await box.git("fetch", "-q", "origin", "refs/pull/7/head:theirs", in: tree.path)
        try await box.git("checkout", "-q", "theirs", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits == 1, "nothing says where it is from")
        try await box.git("config", "branch.theirs.remote", "origin", in: tree.path)
        try await box.git("config", "branch.theirs.merge", "refs/pull/7/head", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits == 0)
        try box.write("ours", to: "ours", in: tree.path)
        try await box.commitAll("Ours", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch)?.commits == 1)
    }

    @Test func withoutARemoteOrACommitOrARepository() async throws {
        let box = try await GitSandbox().makeShop(remote: false)
        #expect(try await box.worker.unpushed(at: box.shop, branch: nil) == .init(files: 0, commits: 0, hasRemote: false))
        let tree = try await worktree(box)
        try box.write("x", to: "x", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try box.write("y", to: "y", in: tree.path)
        #expect(try await box.worker.unpushed(at: tree.path, branch: tree.branch) == .init(files: 1, commits: 1, hasRemote: false))

        try await box.git("init", "-q", box.root + "/empty", in: box.root)
        try box.write("x", to: "x", in: box.root + "/empty")
        #expect(try await box.worker.unpushed(at: box.root + "/empty", branch: nil) == .init(files: 1, commits: 0, hasRemote: false))
        try FileManager.default.createDirectory(atPath: box.root + "/plain", withIntermediateDirectories: true)
        #expect(try await box.worker.unpushed(at: box.root + "/plain", branch: nil) == nil)
        #expect(try await box.worker.unpushed(at: box.root + "/gone", branch: nil) == nil)
    }

    @Test func aRepositoryGitCannotReadIsNotSaidToBePushed() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write("broken", to: ".git/index")
        await #expect(throws: (any Error).self) { try await box.worker.unpushed(at: box.shop, branch: nil) }
    }
}

@Suite @MainActor struct FolderWatchingTests {
    @Test func looksAgainAfterAChangeButNotWithoutRest() async throws {
        var looks: [Int] = [], open: CheckedContinuation<Void, Never>?
        let checks = FolderChecks<Int>(rest: .milliseconds(300)) { id in
            looks.append(id)
            if looks.count == 1 { await withCheckedContinuation { open = $0 } }
        }
        checks.ask(1)
        while open == nil { await Task.yield() }
        // Any number of changes while it is looking make one more look.
        checks.ask(1); checks.ask(1); checks.ask(2)
        while looks.count < 2 { await Task.yield() }
        #expect(looks == [1, 2])
        open?.resume()
        try await Task.sleep(for: .milliseconds(100))
        #expect(looks == [1, 2], "it rests first")
        try await Task.sleep(for: .milliseconds(900))
        #expect(looks == [1, 2, 1])
        checks.ask(1); checks.ask(1, atOnce: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(looks == [1, 2, 1, 1])
        checks.stop()
        checks.ask(3, atOnce: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(looks.count == 4)
    }

    @Test func gitsOwnRecordsAreNoise() {
        #expect(FolderWatcher.isNoise("/a/shop/.git/objects/ab/") && FolderWatcher.isNoise("/a/shop/.git/logs/refs/heads/"))
        #expect(!FolderWatcher.isNoise("/a/shop/.git/refs/remotes/origin/") && !FolderWatcher.isNoise("/a/shop/.git/") && !FolderWatcher.isNoise("/a/shop/objects/"))
    }

    /// Nobody tells Redcar about an edit or a push in Terminal.
    @Test func changesFromOutsideShowByThemselves() async throws {
        let box = try await GitSandbox().makeShop()
        try await withHost(TestHost(realGit: box)) { host in
            let id = try await host.start("say Hello", worktree: true)
            try await host.wait(id, .finished)
            try await host.wait("the first look") { host.agent(id).unpushed == .init(files: 0, commits: 0) }
            let path = host.agent(id).workingPath
            #expect(path != box.shop)
            try await Task.sleep(for: .milliseconds(1_500))
            try box.write("by hand", to: "by hand.txt", in: path)
            try await host.wait("the edit to show") { host.agent(id).unpushed == .init(files: 1, commits: 0) }
            #expect(host.agent(id).hasUnpushedWork)
            try await box.commitAll("By hand", in: path)
            try await host.wait("the commit to show") { host.agent(id).unpushed == .init(files: 0, commits: 1) }
            try await box.git("push", "-q", "origin", "HEAD", in: path)
            try await host.wait("the push to show") { host.agent(id).unpushed == .init(files: 0, commits: 0) }
        }
    }

    @Test func whatWasKnownStandsWhenGitCannotTell() async throws {
        try await withHost(TestHost()) { host in
            host.git.set { $0.unpushed = .init(files: 2, commits: 1) }
            let id = try await host.start("say Hello")
            try await host.wait("the look") { host.agent(id).unpushed?.files == 2 }
            host.git.set { $0.unpushed = nil }
            try await host.say(id, "say Again")
            try await host.wait(id, .finished)
            try await Task.sleep(for: .milliseconds(200))
            #expect(host.agent(id).unpushed == .init(files: 2, commits: 1))
        }
    }
}
#endif
