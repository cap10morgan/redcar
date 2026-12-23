#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// Whether Redcar can tell what exists only on this Mac. A wrong "everything is pushed" is the worst answer.
@Suite struct GitUnpushedTests {
    private func worktree(_ box: GitSandbox, _ name: String = "x") async throws -> Worktree { try await box.worker.makeWorktree(for: box.project, name: name) }

    private func look(_ box: GitSandbox, _ path: String, _ branch: String?, worker: GitWorker? = nil, since: Date = .distantPast, tell: @escaping @Sendable (UnpushedNews) -> Void = { _ in }) async throws -> Agent.Unpushed? {
        try await (worker ?? box.worker).unpushed(.init(path: path, project: box.shop, branch: branch, since: since), tell: tell)
    }

    /// Looks until the answer is `wanted`, as the engine does when a remote had news.
    private func look(_ box: GitSandbox, _ tree: Worktree, worker: GitWorker, until wanted: Agent.Unpushed) async throws -> Bool {
        for _ in 0..<200 {
            if try await look(box, tree.path, tree.branch, worker: worker) == wanted { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    @Test func followsWorkFromEditToPush() async throws {
        let box = try await GitSandbox.hostile().makeShop()
        let tree = try await worktree(box)
        func now() async throws -> Agent.Unpushed? { try await look(box, tree.path, tree.branch) }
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
        #expect(try await look(box, tree.path, tree.branch)?.isEmpty == true)
    }

    @Test func workLeftOnTheAgentsBranchCountsWhenAnotherIsCheckedOut() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        try box.write("x", to: "x", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try await box.git("checkout", "-q", "--detach", "origin/main", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch) == .init(files: 0, commits: 1, away: 1), "pushing from here would leave it behind")
        #expect(try await look(box, tree.path, nil, since: .now.addingTimeInterval(60)) == .init(files: 0, commits: 0))
    }

    @Test func aSquashedBranchIsNoLongerOnlyHere() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        for word in ["a", "b"] {
            try box.write(word, to: word, in: tree.path)
            try await box.commitAll(word, in: tree.path)
        }
        #expect(try await look(box, tree.path, tree.branch)?.commits == 2)
        try await box.git("merge", "-q", "--squash", tree.branch)
        try await box.git("commit", "-q", "-m", "Squashed")
        #expect(try await look(box, tree.path, tree.branch)?.commits == 2, "merged, but only here")
        try await box.git("push", "-q", "origin", "main")
        #expect(try await look(box, tree.path, tree.branch)?.commits == 0)
        try box.write("c", to: "c", in: tree.path)
        try await box.commitAll("After the merge", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch)?.commits ?? 0 > 0)
    }

    /// Reviewing means checking out commits that git keeps no record of on any remote.
    @Test func someoneElsesPullRequestIsNotWorkOfOurs() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box), other = box.root + "/other"
        let memory = URL(filePath: box.root + "/memory.json"), worker = GitWorker(environment: box.environment, memory: memory, pause: .zero)
        try await box.git("clone", "-q", box.root + "/origin.git", other, in: box.root)
        try box.write("theirs", to: "theirs", in: other)
        try await box.commitAll("Theirs", in: other)
        try await box.git("push", "-q", "origin", "HEAD:refs/pull/7/head", in: other)
        try await box.git("fetch", "-q", "origin", "refs/pull/7/head", in: tree.path)
        try await box.git("checkout", "-q", "FETCH_HEAD", in: tree.path)
        #expect(try await look(box, tree, worker: worker, until: .init(files: 0, commits: 0)))
        // Its author goes on. The commit here is no longer the newest one there.
        try await box.git("commit", "-q", "--allow-empty", "-m", "More", in: other)
        try await box.git("push", "-q", "origin", "HEAD:refs/pull/7/head", in: other)
        let later = GitWorker(environment: box.environment, memory: memory, pause: .zero)
        #expect(try await look(box, tree.path, tree.branch, worker: later)?.commits == 0, "remembered, also after a restart")
        try box.write("ours", to: "ours", in: tree.path)
        try await box.commitAll("Ours", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch, worker: later)?.commits == 1)
    }

    @Test func aPushFromACloneWithoutRecordsIsNoticed() async throws {
        let box = try await GitSandbox().makeShop(), clone = box.root + "/narrow"
        try await box.git("clone", "-q", "--single-branch", box.root + "/origin.git", clone, in: box.root)
        try await box.git("checkout", "-q", "-b", "work", in: clone)
        try await box.git("commit", "-q", "--allow-empty", "-m", "Work", in: clone)
        let worker = GitWorker(environment: box.environment, pause: .zero), tree = Worktree(path: clone, branch: "work")
        #expect(try await look(box, clone, "work", worker: worker)?.commits == 1)
        try await box.git("push", "-q", "origin", "HEAD", in: clone)
        try await box.git("commit", "-q", "--amend", "--allow-empty", "-m", "Work again", in: clone)
        try await box.git("push", "-q", "-f", "origin", "HEAD", in: clone)
        #expect(try await look(box, tree, worker: worker, until: .init(files: 0, commits: 0)))
    }

    @Test func aBranchDeletedOnTheRemoteIsOnlyHereAgain() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box), worker = GitWorker(environment: box.environment, pause: .zero)
        try await box.git("commit", "-q", "--allow-empty", "-m", "Work", in: tree.path)
        try await box.git("push", "-q", "origin", "HEAD", in: tree.path)
        try await box.git("branch", "-D", tree.branch, in: box.root + "/origin.git")
        #expect(try await look(box, tree.path, tree.branch, worker: worker)?.commits == 0)
        let (news, tell) = AsyncStream.makeStream(of: Void.self)
        _ = try await worker.unpushed(.init(path: tree.path, project: box.shop, branch: tree.branch, since: .distantPast, doubtsRemote: true)) { _ in tell.finish() }
        for await _ in news {}
        #expect(try await look(box, tree.path, tree.branch, worker: worker)?.commits == 1)
        try await box.git("push", "-q", "origin", "HEAD", in: tree.path)
        try await box.git("commit", "-q", "--allow-empty", "-m", "More", in: tree.path)
        try await box.git("push", "-q", "origin", "HEAD", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch, worker: worker)?.commits == 0, "pushed again")
    }

    /// A remote behind a VPN that is off.
    @Test func aRemoteThatDoesNotAnswerHoldsNothingUp() async throws {
        let box = try await GitSandbox(extra: ["GIT_SSH_COMMAND": "sleep 30; false"]).makeShop()
        let tree = try await worktree(box)
        try await box.git("remote", "set-url", "origin", "ssh://git@example.com/shop.git")
        try await box.git("fetch", "-q", box.root + "/origin.git", "main", in: tree.path)
        try box.write("x", to: "x", in: tree.path)
        // Not made here as far as git's log says, so the remote is asked.
        try await box.git("update-ref", "refs/heads/redcar/x", try await box.git("commit-tree", "-m", "Theirs", "-p", "HEAD", "HEAD^{tree}", in: tree.path), in: tree.path)
        try await box.git("reflog", "expire", "--expire=now", "--all", in: tree.path)
        let start = ContinuousClock.now
        #expect(try await look(box, tree.path, tree.branch)?.commits == 1)
        #expect(start.duration(to: .now) < .seconds(10))
    }

    @Test(arguments: ["head", "HEAD", "main"]) func aFileNamedLikeABranchConfusesNobody(name: String) async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        try box.write("x", to: name + "/file", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try box.write("y", to: name + "/other", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch) == .init(files: 1, commits: 1))
        #expect(try await box.worker.shipPlan(for: Agent(title: "x", reason: .person(device: nil), state: .finished, activity: "", projectPath: box.shop, workingPath: tree.path, branch: tree.branch)).unpushedCommits == ["Work"])
    }

    @Test func workOutlivesItsFolder() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        try await box.git("commit", "-q", "--allow-empty", "-m", "Work", in: tree.path)
        try FileManager.default.removeItem(atPath: tree.path)
        #expect(try await look(box, tree.path, tree.branch)?.commits == 1)
        try await box.git("worktree", "prune")
        try await box.git("branch", "-D", tree.branch)
        #expect(try await look(box, tree.path, tree.branch)?.isEmpty == true)

        let second = try await worktree(box, "y")
        try FileManager.default.moveItem(atPath: box.shop, toPath: box.root + "/moved")
        await #expect(throws: (any Error).self) { try await look(box, second.path, second.branch) }
        try FileManager.default.removeItem(atPath: second.path)
        await #expect(throws: (any Error).self) { try await look(box, second.path, second.branch) }
    }

    /// On branches Redcar didn't make, or on none. The folder's own log, which says so, is gone with it.
    @Test(arguments: [true, false]) func workOnAnotherBranchOutlivesTheFolderToo(onBranch: Bool) async throws {
        let box = try await GitSandbox().makeShop()
        let file = URL(filePath: box.root + "/memory.json"), worker = GitWorker(environment: box.environment, memory: file, pause: .zero)
        let tree = try await worktree(box)
        try await box.git("switch", "-q", onBranch ? "-cgift-cards" : "--detach", in: tree.path)
        try box.write("put away", to: "list.txt", in: tree.path)
        if onBranch { try await box.git("stash", in: tree.path) } else { try await box.git("checkout", "-q", "list.txt", in: tree.path) }
        try await box.git("commit", "-q", "--allow-empty", "-m", "Work", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch, worker: worker) == .init(files: 0, commits: 1, stashes: onBranch ? 1 : 0))
        try await box.git("worktree", "remove", tree.path)
        #expect(try await look(box, tree.path, tree.branch, worker: worker) == .init(files: 0, commits: 1, stashes: onBranch ? 1 : 0))
        let later = GitWorker(environment: box.environment, memory: file, pause: .zero)
        #expect(try await look(box, tree.path, tree.branch, worker: later)?.commits == 1, "also after a restart")
        guard onBranch else { return }
        try await box.git("push", "-q", "origin", "gift-cards")
        try await box.git("stash", "drop")
        #expect(try await look(box, tree.path, tree.branch, worker: later)?.isEmpty == true)
    }

    @Test func workLeftElsewhereCounts() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("commit", "-q", "--allow-empty", "-m", "Old", in: box.shop)
        try await box.git("push", "-q", "origin", "main")
        try await box.git("checkout", "-q", "-b", "long-ago")
        try await box.git("commit", "-q", "--allow-empty", "-m", "Not the agent's")
        try await box.git("checkout", "-q", "main")
        try await Task.sleep(for: .milliseconds(1_100))
        let start = Date.now
        func shared() async throws -> Agent.Unpushed? { try await look(box, box.shop, nil, since: start) }
        #expect(try await shared()?.isEmpty == true, "it was there before the agent")
        try await Task.sleep(for: .milliseconds(1_100))
        try await box.git("checkout", "-q", "-b", "feature")
        try await box.git("commit", "-q", "--allow-empty", "-m", "Feature")
        try await box.git("checkout", "-q", "main")
        #expect(try await shared()?.commits == 1)
        try await box.git("checkout", "-q", "--detach")
        try await box.git("commit", "-q", "--allow-empty", "-m", "On no branch")
        try await box.git("checkout", "-q", "main")
        #expect(try await shared()?.commits == 2)
        try box.write("put away", to: "list.txt")
        #expect(try await shared()?.files == 1)
        try await box.git("stash")
        #expect(try await shared() == .init(files: 0, commits: 2, away: 2, stashes: 1))
        try await box.git("checkout", "-q", "feature")
        #expect(try await shared() == .init(files: 0, commits: 2, away: 1, stashes: 1))
        try await box.git("checkout", "-q", "main")
        // Another agent of the same repository has nothing to do with any of it.
        let tree = try await worktree(box)
        #expect(try await look(box, tree.path, tree.branch, since: start)?.isEmpty == true)
    }

    @Test func aRebaseInTheMiddleHidesNothing() async throws {
        let box = try await GitSandbox().makeShop()
        let tree = try await worktree(box)
        for word in ["a", "b", "c"] { try await box.git("commit", "-q", "--allow-empty", "-m", word, in: tree.path) }
        _ = try? await Shell.run("git", ["rebase", "-i", "--keep-empty", "HEAD~3"], in: tree.path, environment: box.environment.merging(["GIT_SEQUENCE_EDITOR": "sed -i '' '1i\\\nbreak\n'"]) { $1 })
        #expect(FileManager.default.fileExists(atPath: box.shop + "/.git/worktrees/corner-shop-x/rebase-merge"))
        #expect(try await look(box, tree.path, nil)?.commits == 3)
    }

    @Test func aMergeDriverThatDropsAChangeDoesNotMakeItMerged() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write("list.txt merge=ours\n", to: ".gitattributes")
        try await box.git("config", "merge.ours.driver", "true")
        try await box.commitAll("Attributes")
        try await box.git("push", "-q", "origin", "main")
        let tree = try await worktree(box)
        try box.write("agent\n", to: "list.txt", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try box.write("main\n", to: "list.txt")
        try await box.commitAll("Main")
        try await box.git("push", "-q", "origin", "main")
        #expect(try await look(box, tree.path, tree.branch)?.commits == 1)
        await #expect(throws: HostError.self) { try await box.worker.removeWorktree(tree, project: box.shop) }
    }

    @Test func repositoriesInsideAreSearched() async throws {
        let box = try await GitSandbox().makeShop()
        #expect(try await box.worker.repositoriesWithWork(in: box.shop) == 0)
        try box.write("vendor/\n", to: ".gitignore")
        try await box.commitAll("Ignore")
        try await box.git("push", "-q", "origin", "main")
        try await box.git("clone", "-q", box.root + "/origin.git", box.shop + "/vendor/lib", in: box.root)
        #expect(try await box.worker.repositoriesWithWork(in: box.shop) == 0)
        try await box.git("commit", "-q", "--allow-empty", "-m", "Inside", in: box.shop + "/vendor/lib")
        #expect(try await box.worker.repositoriesWithWork(in: box.shop) == 1)
        // A folder that only holds repositories.
        #expect(try await box.worker.repositoriesWithWork(in: box.root) == 1)
    }

    @Test func aRemoteByAnotherNameKnowsWhatWasSquashed() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("remote", "rename", "origin", "upstream")
        let path = box.root + "/side"
        try await box.git("worktree", "add", "-q", "-b", "side", path)
        try box.write("x", to: "x", in: path)
        try await box.commitAll("Work", in: path)
        #expect(try await look(box, path, "side")?.commits == 1)
        try await box.git("merge", "-q", "--squash", "side")
        try await box.git("commit", "-q", "-m", "Squashed")
        try await box.git("push", "-q", "upstream", "main")
        #expect(try await look(box, path, "side")?.commits == 0)
    }

    @Test func withoutARemoteOrACommitOrARepository() async throws {
        let box = try await GitSandbox().makeShop(remote: false)
        #expect(try await look(box, box.shop, nil, since: .now.addingTimeInterval(60)) == .init(files: 0, commits: 0, hasRemote: false))
        let tree = try await worktree(box)
        try box.write("x", to: "x", in: tree.path)
        try await box.commitAll("Work", in: tree.path)
        try box.write("y", to: "y", in: tree.path)
        #expect(try await look(box, tree.path, tree.branch, since: .now.addingTimeInterval(60)) == .init(files: 1, commits: 1, hasRemote: false))
        try await box.git("merge", "-q", tree.branch)
        #expect(try await look(box, tree.path, tree.branch, since: .now.addingTimeInterval(-60))?.commits ?? 0 > 0, "merging it here pushes nothing")

        try await box.git("init", "-q", box.root + "/empty", in: box.root)
        try box.write("x", to: "x", in: box.root + "/empty")
        #expect(try await look(box, box.root + "/empty", nil) == .init(files: 1, commits: 0, hasRemote: false))
        try FileManager.default.createDirectory(atPath: box.root + "/plain", withIntermediateDirectories: true)
        #expect(try await look(box, box.root + "/plain", nil) == nil)
        await #expect(throws: (any Error).self, "a folder that is gone") { _ = try await box.worker.unpushed(.init(path: box.root + "/gone", project: box.root + "/gone", branch: nil, since: .now)) { _ in } }
    }

    @Test func aRepositoryGitCannotReadIsNotSaidToBePushed() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write("broken", to: ".git/index")
        await #expect(throws: (any Error).self) { try await look(box, box.shop, nil) }
    }
}

@Suite @MainActor struct FolderWatchingTests {
    @Test func looksAgainAfterAChangeButNotWithoutRest() async throws {
        var looks: [(id: Int, at: ContinuousClock.Instant)] = [], open: CheckedContinuation<Void, Never>?
        let rest = Duration.milliseconds(300)
        let checks = FolderChecks<Int>(rest: rest) { id in
            looks.append((id, .now))
            if looks.count == 1 { await withCheckedContinuation { open = $0 } }
        }
        func wait(for count: Int) async throws {
            for _ in 0..<2_000 where looks.count < count { try await Task.sleep(for: .milliseconds(5)) }
            #expect(looks.count == count)
        }
        checks.ask(1)
        for _ in 0..<2_000 where open == nil { try await Task.sleep(for: .milliseconds(5)) }
        // Any number of changes while it is looking make one more look.
        checks.ask(1); checks.ask(1); checks.ask(2)
        try await wait(for: 2)
        #expect(looks.map(\.id) == [1, 2])
        let ended = ContinuousClock.now
        open?.resume()
        try await wait(for: 3)
        #expect(looks[2].id == 1 && ended.duration(to: looks[2].at) >= rest, "it rests first")
        let asked = ContinuousClock.now
        checks.ask(3); checks.ask(1); checks.ask(1, atOnce: true)
        try await wait(for: 5)
        #expect(looks[3...].map(\.id).sorted() == [1, 3] && asked.duration(to: looks[4].at) < .seconds(5))
        checks.stop()
        checks.ask(4, atOnce: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(looks.count == 5)
    }

    @Test func aChangeConcernsOnlyThoseItIsAbout() {
        let main = WatchedFolder(folder: "/a/shop", own: "/a/shop/.git", shared: "/a/shop/.git")
        let x = WatchedFolder(folder: "/a/shop-x", own: "/a/shop/.git/worktrees/shop-x", shared: "/a/shop/.git")
        func touches(_ path: String) -> [Bool] { [main, x].flatMap { [$0.isTouched(at: path).own, $0.isTouched(at: path).shared] } }
        #expect(touches("/a/shop/src") == [true, false, false, false])
        #expect(touches("/a/shop-x/src") == [false, false, true, false])
        #expect(touches("/a/shop/.git/worktrees/shop-x") == [false, false, true, false])
        #expect(touches("/a/shop/.git/worktrees/shop-y") == [false, false, false, false])
        #expect(touches("/a/shop/.git/refs/remotes/origin") == [true, true, false, true])
        #expect(touches("/a/shop/.git") == [true, true, false, true])
        #expect(touches("/a/shop/.git/objects/ab") == [false, false, false, false] && touches("/a/shop/.git/logs/refs") == [false, false, false, false])
        #expect(touches("/a") == [false, false, false, false])
        #expect(["/a", "/", "/a/shop/.git"].allSatisfy { x.isTouched(at: $0, below: true) == (true, true) })
        #expect(!WatchedFolder(folder: "/a/shop").isTouched(at: "/a/shop-x").own)
    }

    @Test func nothingIsMissedWhenAnotherFolderIsAdded() async throws {
        let root = (NSTemporaryDirectory() + "redcar-watch-" + UUID().uuidString)
        for name in ["a", "b", "c"] { try FileManager.default.createDirectory(atPath: root + "/" + name, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(atPath: root) }
        let watcher = FolderWatcher(), real = root.realPath
        var seen: Set<String> = []
        watcher.onChange = { seen.formUnion($0.map(\.path)) }
        watcher.watch([real + "/a"])
        try await Task.sleep(for: .milliseconds(800))
        try Data().write(to: URL(filePath: root + "/a/one"))
        watcher.watch([real + "/a", real + "/b"])
        try Data().write(to: URL(filePath: root + "/b/two"))
        watcher.watch([real + "/a", real + "/b", real + "/c"])
        for _ in 0..<200 where !seen.isSuperset(of: [real + "/a", real + "/b"]) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(seen.isSuperset(of: [real + "/a", real + "/b"]))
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

    @Test func aFolderThatBecomesARepositoryIsFollowed() async throws {
        let box = try GitSandbox()
        try FileManager.default.createDirectory(atPath: box.shop, withIntermediateDirectories: true)
        try await withHost(TestHost(realGit: box)) { host in
            let id = try await host.start("say Hello")
            try await host.wait(id, .finished)
            try await Task.sleep(for: .milliseconds(1_200))
            #expect(!host.agent(id).hasUnpushedWork)
            try await box.git("init", "-q", box.shop, in: box.root)
            try box.write("x", to: "x")
            try await host.wait("the new file") { host.agent(id).unpushed?.files == 1 }
            try await box.commitAll("First")
            try await host.wait("the commit") { host.agent(id).unpushed?.files == 0 }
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
            // The doubt may have come by now, on a busy Mac.
            #expect(host.agent(id).unpushed?.files == 2 && host.agent(id).unpushed?.commits == 1)
            try await host.wait("the doubt") { host.agent(id).unpushed?.isUnsure == true }
            #expect(host.agent(id).unpushed?.files == 2 && host.agent(id).hasUnpushedWork)
        }
    }
}
#endif
