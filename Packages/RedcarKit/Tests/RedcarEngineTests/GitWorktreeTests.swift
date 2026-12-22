#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct GitWorktreeTests {
    // MARK: Making

    @Test func startsFromTheFreshlyFetchedDefaultBranchAndLeavesTheCheckoutAlone() async throws {
        let box = try await GitSandbox.hostile().makeShop()
        // Someone else pushes.
        try await box.git("clone", "-q", box.root + "/origin.git", box.root + "/other", in: box.root)
        try box.write("new", to: "pushed.txt", in: box.root + "/other")
        try await box.commitAll("Pushed by someone else", in: box.root + "/other")
        try await box.git("push", "-q", "origin", "main", in: box.root + "/other")
        // The user is in the middle of something.
        try await box.git("switch", "-q", "-c", "mine")
        try box.write("stashed", to: "list.txt")
        try await box.git("stash")
        try box.write("staged", to: "staged.txt")
        try await box.git("add", "staged.txt")
        try box.write("changed", to: "list.txt")
        try box.write("untracked", to: "scratch.txt")
        let before = try await box.checkoutState()

        let worktree = try await box.worker.makeWorktree(for: box.project, name: "SHOP-148")
        #expect(worktree == Worktree(path: box.root + "/corner-shop-shop-148", branch: "redcar/shop-148"))
        #expect(box.read("pushed.txt", in: worktree.path) == "new")
        #expect(!box.exists(worktree.path + "/scratch.txt"))
        #expect(try await box.git("branch", "--show-current", in: worktree.path) == "redcar/shop-148")
        #expect(try await box.checkoutState() == before)
        #expect(!box.exists(box.shop + "/.git/FETCH_HEAD"))
        // Nothing to push to yet: a plain push must not go to main.
        #expect((try? await box.git("rev-parse", "@{upstream}", in: worktree.path)) == nil)
    }

    @Test func worksOfflineWithoutARemoteAndWithoutCommits() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("remote", "set-url", "origin", box.root + "/gone.git")
        #expect(box.exists(try await box.worker.makeWorktree(for: box.project, name: "offline").path + "/list.txt"))
        try await box.git("remote", "remove", "origin")
        #expect(box.exists(try await box.worker.makeWorktree(for: box.project, name: "alone").path + "/list.txt"))

        let empty = Project(path: box.root + "/empty", isGitRepository: true)
        try await box.git("init", "-q", empty.path, in: box.root)
        #expect(await message { _ = try await box.worker.makeWorktree(for: empty, name: "x") }?.contains("no commits yet") == true)
        try await box.git("remote", "add", "origin", box.root + "/gone.git", in: empty.path)
        #expect(await message { _ = try await box.worker.makeWorktree(for: empty, name: "x") }?.contains("Couldn't fetch from origin") == true)
        try FileManager.default.createDirectory(atPath: box.root + "/plain", withIntermediateDirectories: false)
        #expect(await message { _ = try await box.worker.makeWorktree(for: Project(path: box.root + "/plain", isGitRepository: false), name: "x") }?.contains("isn't a git repository") == true)
    }

    @Test(arguments: [
        ("SHOP-148", "shop-148"), ("Fix: the *cart* total?!", "fix-the-cart-total"), ("../../etc", "etc"), ("--force", "force"),
        ("Crème brûlée.lock", "creme-brulee-lock"), ("🚋🚋", "agent"), ("", "agent"), ("a\nb\u{0}c", "a-b-c"),
        ("0123456789 0123456789 0123456789 012345 789", "0123456789-0123456789-0123456789-012345"),
    ])
    func makesSafeNames(name: String, slug: String) {
        #expect(GitWorker.slug(name) == slug)
    }

    @Test func numbersNamesThatAreTaken() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        try FileManager.default.createDirectory(atPath: box.root + "/corner-shop-a", withIntermediateDirectories: false)
        try await box.git("branch", "redcar/a-2")
        // Pushed from another Mac.
        try await box.git("push", "-q", "origin", "main:redcar/a-3")
        #expect(try await worker.makeWorktree(for: box.project, name: "a").branch == "redcar/a-4")
        #expect(try await worker.makeWorktree(for: box.project, name: "A").path.hasSuffix("/corner-shop-a-5"))
        #expect(!box.exists(box.root + "/corner-shop-a-2"))
    }

    @Test func makesManyAtOnce() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker, project = box.project
        let made = try await withThrowingTaskGroup(of: Worktree.self) { group in
            for index in 0..<8 { group.addTask { try await worker.makeWorktree(for: project, name: index < 5 ? "same" : "other") } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(made.map(\.path)).count == 8)
        #expect(Set(made.map(\.branch)) == ["redcar/same", "redcar/same-2", "redcar/same-3", "redcar/same-4", "redcar/same-5", "redcar/other", "redcar/other-2", "redcar/other-3"])
        for worktree in made { #expect(box.exists(worktree.path + "/list.txt")) }
        #expect(try await worker.git(box.shop).worktrees().count == 9)
    }

    @Test func copiesIgnoredFilesThatAreAskedFor() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write(".env*\n/secrets/\n*.log\nlinked\n", to: ".gitignore")
        try box.write("# what agents need\n.env*\n!.env.old\nsecrets/\nnotes.txt\nlinked\n", to: ".worktreeinclude")
        try await box.commitAll("Ignore")
        try await box.git("push", "-q")
        for path in [".env", ".env.old", "app/.env.local", "secrets/a key\n.pem", "debug.log", "notes.txt"] { try box.write(path, to: path) }
        try FileManager.default.createSymbolicLink(atPath: box.shop + "/linked", withDestinationPath: "/no/such")

        let folder = try await box.worker.makeWorktree(for: box.project, name: "x").path
        #expect(box.read(".env", in: folder) == ".env")
        #expect(box.read("app/.env.local", in: folder) == "app/.env.local")
        #expect(box.read("secrets/a key\n.pem", in: folder) != nil)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/linked")) == "/no/such")
        #expect(!box.exists(folder + "/.env.old"), "taken out again by the file")
        #expect(!box.exists(folder + "/debug.log"), "not asked for")
        #expect(!box.exists(folder + "/notes.txt"), "not ignored, so it is the user's unsaved work")
    }

    @Test func runsTheSetupScriptAndTakesTheWorktreeBackIfItFails() async throws {
        let box = try await GitSandbox().makeShop()
        var project = box.project
        project.setupScript = "echo ready > setup.txt\npwd >> setup.txt"
        let worktree = try await box.worker.makeWorktree(for: project, name: "x")
        #expect(box.read("setup.txt", in: worktree.path) == "ready\n\(worktree.path)\n")

        project.setupScript = "echo installing\necho 'no such package' >&2; false\necho never"
        let text = await message { _ = try await box.worker.makeWorktree(for: project, name: "y") }
        #expect(text == "The project's setup script failed, so the agent didn't start.\n\ninstalling\nno such package")
        #expect(!box.exists(box.root + "/corner-shop-y"))
        #expect(await box.worker.git(box.shop).existing(["refs/heads/redcar/y"]).isEmpty)
        #expect(try await box.worker.git(box.shop).worktrees().count == 2)
    }

    @Test func cleansUpWhenStopped() async throws {
        let box = try await GitSandbox().makeShop()
        var project = box.project
        project.setupScript = "touch started; sleep 60"
        let worker = box.worker
        let task = Task { [project] in try await worker.makeWorktree(for: project, name: "x") }
        while !box.exists(box.root + "/corner-shop-x/started") { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!box.exists(box.root + "/corner-shop-x"))
        #expect(await worker.git(box.shop).existing(["refs/heads/redcar/x"]).isEmpty)
    }

    @Test func aFailingCheckoutHookDoesNotStopTheAgent() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write("#!/bin/sh\nexit 1\n", to: ".git/hooks/post-checkout")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.shop + "/.git/hooks/post-checkout")
        #expect(box.exists(try await box.worker.makeWorktree(for: box.project, name: "x").path + "/list.txt"))
    }

    // MARK: Removing

    /// A sandbox with the worktree `redcar/x`.
    private func withWorktree(remote: Bool = true) async throws -> (GitSandbox, Worktree) {
        let box = try await GitSandbox().makeShop(remote: remote)
        return (box, try await box.worker.makeWorktree(for: box.project, name: "x"))
    }

    private func refusal(_ box: GitSandbox, _ path: String) async -> String? {
        let text = await message { try await box.worker.removeWorktree(at: path, project: box.shop) }
        #expect(box.exists(path) == (text != nil))
        return text
    }

    @Test func removesACleanWorktreeAndItsBranch() async throws {
        let (box, worktree) = try await withWorktree()
        try box.write("*.log\n", to: ".git/info/exclude")
        try box.write("ignored", to: "debug.log", in: worktree.path)
        let before = try await box.checkoutState()
        #expect(await refusal(box, worktree.path) == nil)
        #expect(try await box.git("branch", "--list", "redcar/*") == "")
        #expect(try await box.checkoutState() == before)
    }

    @Test func refusesToLoseUncommittedOrUntrackedFiles() async throws {
        let (box, worktree) = try await withWorktree()
        try box.write("new", to: "new.txt", in: worktree.path)
        #expect(await refusal(box, worktree.path) == "“corner-shop-x” has 1 file that isn't committed. Commit or discard it first.")
        try box.write("changed", to: "list.txt", in: worktree.path)
        #expect(await refusal(box, worktree.path)?.contains("2 files that aren't committed") == true)
        #expect(box.read("new.txt", in: worktree.path) == "new")
    }

    @Test func refusesToLoseCommitsUntilTheyArePushed() async throws {
        let (box, worktree) = try await withWorktree()
        try box.write("new", to: "new.txt", in: worktree.path)
        try await box.commitAll("New", in: worktree.path)
        #expect(await refusal(box, worktree.path) == "“corner-shop-x” has 1 commit that isn't pushed. Push it first.")
        try await box.worker.push(at: worktree.path)
        try box.write("newer", to: "new.txt", in: worktree.path)
        try await box.commitAll("Newer", in: worktree.path)
        #expect(await refusal(box, worktree.path)?.contains("1 commit") == true)
        try await box.worker.push(at: worktree.path)
        #expect(await refusal(box, worktree.path) == nil)
    }

    @Test func removesWorkThatWasMergedOnlyLocally() async throws {
        let (box, worktree) = try await withWorktree(remote: false)
        try box.write("new", to: "new.txt", in: worktree.path)
        try await box.commitAll("New", in: worktree.path)
        #expect(await refusal(box, worktree.path) == "“corner-shop-x” has 1 commit that isn't in main yet. Merge it first.")
        try await box.git("merge", "-q", "redcar/x")
        #expect(await refusal(box, worktree.path) == nil)
    }

    /// Squash-merged on GitHub and the branch deleted there. `laterEdit` changes the same lines on main again.
    @Test(arguments: [false, true]) func removesWorkThatWasSquashed(laterEdit: Bool) async throws {
        let (box, worktree) = try await withWorktree()
        for (index, text) in ["one\n2\nthree\n", "one\n2\n3\n"].enumerated() {
            try box.write(text, to: "list.txt", in: worktree.path)
            try await box.commitAll("Step \(index)", in: worktree.path)
        }
        #expect(await refusal(box, worktree.path)?.contains("2 commits that aren't pushed") == true)
        try box.write("other", to: "other.txt")
        try await box.commitAll("Unrelated")
        try await box.git("merge", "-q", "--squash", "redcar/x")
        try await box.git("commit", "-q", "-m", "Squashed")
        if laterEdit {
            try box.write("uno\ndos\ntres\n", to: "list.txt")
            try await box.commitAll("Later")
        }
        try await box.git("push", "-q", "origin", "main")
        #expect(await refusal(box, worktree.path) == nil)
    }

    @Test func keepsCommitsThatUndoEachOther() async throws {
        let (box, worktree) = try await withWorktree()
        try box.write("idea", to: "idea.txt", in: worktree.path)
        try await box.commitAll("Try", in: worktree.path)
        try await box.git("revert", "--no-edit", "HEAD", in: worktree.path)
        #expect(await refusal(box, worktree.path)?.contains("2 commits") == true)
    }

    @Test func removesOnlyWhatRedcarMade() async throws {
        let (box, worktree) = try await withWorktree()
        try await box.git("worktree", "add", "-q", "-b", "mine", box.root + "/mine")
        try await box.git("clone", "-q", box.root + "/origin.git", box.root + "/clone", in: box.root)
        try await box.git("switch", "-q", "-c", "redcar/y", in: box.root + "/clone")
        #expect(await refusal(box, box.root + "/mine")?.contains("isn't on a branch Redcar made") == true)
        #expect(await refusal(box, box.root + "/clone")?.contains("isn't a worktree of “corner-shop”") == true)
        #expect(await refusal(box, box.root)?.contains("isn't a worktree") == true)
        // Not even the main checkout, whatever it is on, nor a folder inside a worktree.
        try await box.git("switch", "-q", "-c", "redcar/z")
        #expect(await refusal(box, box.shop)?.contains("isn't a worktree") == true)
        try box.write("ignored", to: ".git/x", in: box.root + "/clone")
        try await box.git("switch", "-q", "--detach", in: worktree.path)
        #expect(await refusal(box, worktree.path)?.contains("isn't on a branch") == true)
        try await box.git("switch", "-q", "redcar/x", in: worktree.path)
        try await box.git("worktree", "lock", "--reason", "on a trip", worktree.path)
        #expect(await refusal(box, worktree.path)?.contains("locked (on a trip)") == true)
    }

    @Test func forgetsAWorktreeSomeoneDeletedByHandUnlessItHasWork() async throws {
        let (box, worktree) = try await withWorktree()
        try box.write("new", to: "new.txt", in: worktree.path)
        try await box.commitAll("New", in: worktree.path)
        try FileManager.default.removeItem(atPath: worktree.path)
        #expect(await message { try await box.worker.removeWorktree(at: worktree.path, project: box.shop) }?.contains("1 commit") == true)
        try await box.git("push", "-q", "origin", "redcar/x")
        try await box.worker.removeWorktree(at: worktree.path, project: box.shop)
        #expect(try await box.worker.git(box.shop).worktrees().count == 1)
    }
}
#endif
