#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct GitShippingTests {
    private func agent(_ box: GitSandbox, path: String? = nil, title: String = "Take gift cards off the total", outcome: String? = nil, reason: Agent.Reason = .person(device: nil)) -> Agent {
        Agent(title: title, reason: reason, state: .finished, activity: "Done", outcome: outcome, projectPath: box.shop, workingPath: path)
    }

    // MARK: Commit and push

    @Test func commitsAndPushesWhatThePlanListed() async throws {
        let box = try await GitSandbox.hostile().makeShop()
        let worker = box.worker
        let path = try await worker.makeWorktree(for: box.project, name: "x").path
        try await box.git("tag", "-m", "A tag", "v1")
        try box.write("one\n", to: "list.txt", in: path)
        for name in GitChangesTests.names { try box.write("new", to: name, in: path) }
        var plan = try await worker.shipPlan(for: agent(box, path: path))
        #expect(plan.branch == "redcar/x" && plan.base == "main" && plan.problem == nil)
        #expect(plan.remote == box.root + "/origin.git")
        #expect(Set(plan.uncommittedFiles) == Set(GitChangesTests.names + ["list.txt"]))
        #expect(plan.unpushedCommits.isEmpty)
        #expect(plan.suggestedMessage == "Take gift cards off the total")

        let words = "#12: \"Quotes\", $(touch oops) & `ticks`\n\n# Not a comment\n- 100%"
        try await worker.commit(at: path, message: words)
        #expect(try await box.git("log", "-1", "--format=%B", "--no-show-signature", in: path) == words)
        #expect(!box.exists(path + "/oops"))
        plan = try await worker.shipPlan(for: agent(box, path: path))
        #expect(plan.uncommittedFiles.isEmpty)
        #expect(plan.unpushedCommits == ["#12: \"Quotes\", $(touch oops) & `ticks`"])
        #expect(plan.suggestedTitle == plan.unpushedCommits[0])

        try await worker.push(at: path)
        plan = try await worker.shipPlan(for: agent(box, path: path))
        #expect(plan.unpushedCommits.isEmpty)
        #expect(try await box.git("rev-parse", "redcar/x", in: box.root + "/origin.git") == (try await box.git("rev-parse", "HEAD", in: path)))
        #expect(try await box.git("tag", in: box.root + "/origin.git") == "", "only the branch is sent")
        #expect(try await box.git("rev-parse", "--abbrev-ref", "@{upstream}", in: path) == "origin/redcar/x")
    }

    @Test func refusesCommitsThatWouldGoWrong() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        #expect(await message { try await worker.commit(at: box.shop, message: " \n") } == "Write a commit message first.")
        #expect(await message { try await worker.commit(at: box.shop, message: "x") } == "There is nothing to commit.")
        #expect(await message { try await worker.commit(at: box.root, message: "x") }?.contains("isn’t a git repository") == true)
        try await box.git("init", "-q", box.shop + "/nested")
        try box.write("x", to: "nested/file")
        #expect(await message { try await worker.commit(at: box.shop, message: "x") }?.contains("“nested/” is a git repository of its own") == true)
    }

    @Test func respectsHooksAndShowsWhatTheySay() async throws {
        let box = try await GitSandbox().makeShop()
        let hook = box.shop + "/.git/hooks/pre-commit"
        try box.write("#!/bin/sh\necho 'Checking style'\necho '\u{1B}[31mlist.txt: line too long\u{1B}[0m' >&2\nexit 1\n", to: ".git/hooks/pre-commit")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        try box.write("one\n", to: "list.txt")
        #expect(await message { try await box.worker.commit(at: box.shop, message: "x") } == "The commit didn’t go through. Your changes are still here.\n\nChecking style\nlist.txt: line too long")
        #expect(box.read("list.txt") == "one\n")
        #expect(try await box.git("log", "--format=%s") == "First")
    }

    @Test func signsWhenAskedToAndExplainsWhenItCannot() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("config", "commit.gpgsign", "true")
        try await box.git("config", "gpg.format", "ssh")
        for (name, passphrase) in [("open", ""), ("locked", "open sesame")] {
            let made = try await Shell.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", passphrase, "-f", box.root + "/" + name], environment: box.environment)
            #expect(made.succeeded)
        }
        // Without the agent, which on a real Mac would hold the key.
        let worker = GitWorker(environment: box.environment.merging(["SSH_AUTH_SOCK": ""]) { _, new in new })
        try await box.git("config", "user.signingkey", box.root + "/open.pub")
        try box.write("one\n", to: "list.txt")
        try await worker.commit(at: box.shop, message: "Signed")
        #expect(try await box.git("cat-file", "commit", "HEAD").contains("BEGIN SSH SIGNATURE"))

        try await box.git("config", "user.signingkey", box.root + "/locked.pub")
        try box.write("two\n", to: "list.txt")
        #expect(await message { try await worker.commit(at: box.shop, message: "Locked") }?.hasPrefix("Git is set to sign commits, but couldn’t sign this one.") == true)
        #expect(try await box.git("log", "-1", "--format=%s") == "Signed")
    }

    /// The agent may still be at work while the person reads.
    @Test func sendsOnlyWhatWasShown() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        let path = try await worker.makeWorktree(for: box.project, name: "x").path
        try box.write("one", to: "one.txt", in: path)
        var plan = try await worker.shipPlan(for: agent(box, path: path))
        try box.write("two", to: "two.txt", in: path)
        #expect(await message { try await worker.commit(at: path, message: "x", asShown: plan) }?.hasPrefix("Something changed here after you looked") == true)
        #expect(try await box.git("log", "--format=%s", in: path) == "First")

        try await box.commitAll("Shown", in: path)
        plan = try await worker.shipPlan(for: agent(box, path: path))
        #expect(plan.unpushedCommits == ["Shown"])
        try box.write("three", to: "three.txt", in: path)
        try await box.commitAll("Not shown", in: path)
        #expect(await message { try await worker.push(at: path, asShown: plan) }?.hasPrefix("Something changed") == true)
        try await box.git("reset", "-q", "--hard", "HEAD~", in: path)

        try await box.git("init", "-q", "--bare", box.root + "/other.git", in: box.root)
        try await box.git("remote", "set-url", "--add", "--push", "origin", box.root + "/origin.git", in: path)
        try await box.git("remote", "set-url", "--add", "--push", "origin", box.root + "/other.git", in: path)
        #expect(await message { try await worker.push(at: path, asShown: plan) }?.hasPrefix("Something changed") == true)
        #expect(try await worker.shipPlan(for: agent(box, path: path)).remote == "\(box.root)/origin.git and \(box.root)/other.git")
        try await box.git("config", "--unset-all", "remote.origin.pushurl", in: path)

        try await box.git("switch", "-q", "-c", "redcar/y", in: path)
        #expect(await message { try await worker.push(at: path, asShown: plan) }?.hasPrefix("Something changed") == true)
        #expect(await message { _ = try await worker.openPullRequest(at: path, title: "x", body: "", draft: true, asShown: plan) }?.hasPrefix("Something changed") == true)
        try await box.git("switch", "-q", "redcar/x", in: path)
        #expect(try await box.git("branch", "--list", "redcar/*", in: box.root + "/origin.git") == "")
        try await worker.push(at: path, asShown: plan)
        #expect(try await box.git("log", "-1", "--format=%s", "redcar/x", in: box.root + "/origin.git") == "Shown")
    }

    /// Git doesn't keep track of a new branch's place on origin in these.
    @Test(arguments: [["--depth=1"], ["--single-branch"], ["--bare"]]) func shipsFromEveryKindOfClone(options: [String]) async throws {
        let box = try await GitSandbox().makeShop()
        let clone = box.root + "/clone", url = "file://\(box.root)/origin.git"
        _ = try await Shell.run("git", ["clone", "-q"] + options + [url, clone], in: box.root, environment: box.environment)
        var project = clone
        if options == ["--bare"] {
            project = box.root + "/checkout"
            try await box.git("worktree", "add", "-q", project, "main", in: clone)
        }
        let path = try await box.worker.makeWorktree(for: Project(path: project, isGitRepository: true), name: "x").path
        try box.write("new", to: "new.txt", in: path)
        try await box.commitAll("New", in: path)
        try await box.worker.push(at: path)
        #expect(try await box.worker.shipPlan(for: agent(box, path: path)).unpushedCommits.isEmpty)
        try stubGitHub(box, "https://github.com/sam/corner-shop/pull/42\n")
        #expect(try await box.worker.openPullRequest(at: path, title: "x", body: "", draft: true).number == 42)
        // Pushed by the agent itself this time.
        try box.write("newer", to: "new.txt", in: path)
        try await box.commitAll("Newer", in: path)
        try await box.git("push", "-q", "origin", "redcar/x", in: path)
        #expect(try await box.worker.shipPlan(for: agent(box, path: path)).unpushedCommits.isEmpty)
        #expect(try await box.worker.removeWorktree(Worktree(path: path, branch: "redcar/x"), project: project) == nil)
        #expect(!box.exists(path))
    }

    @Test func knowsWhichRepositoriesAProjectIs() async throws {
        let box = try await GitSandbox().makeShop()
        #expect(await box.worker.repositories(at: box.shop).isEmpty)
        try await box.git("remote", "add", "fork", "https://github.com/sam/corner-shop")
        try await box.git("remote", "set-url", "origin", "git@github.com:acme/corner-shop.git")
        #expect(await box.worker.repositories(at: box.shop) == ["acme/corner-shop", "sam/corner-shop"])
        // The names for a second account that people have in their ssh configuration.
        for host in ["work", "github.com-work", "ssh.github.com"] {
            try await box.git("remote", "set-url", "origin", "git@\(host):acme/corner-shop.git")
            #expect(await box.worker.repositories(at: box.shop).first == "acme/corner-shop", "\(host)")
        }
        for host in ["gitlab.com", "github.acme.example", "notgithub.com", "github.com.acme.example"] {
            try await box.git("remote", "set-url", "origin", "git@\(host):acme/corner-shop.git")
            #expect(await box.worker.repositories(at: box.shop).first == "\(host)/acme/corner-shop")
        }
    }

    @Test func asksGitHubForTheNameARepositoryHasNow() async throws {
        let box = try await GitSandbox().makeShop()
        try stubGitHub(box, "sam/old-shop")
        #expect(await box.worker.currentRepository(at: box.shop) == nil, "origin is a folder")
        try await box.git("remote", "set-url", "origin", "git@github.com:acme/corner-shop.git")
        #expect(await box.worker.currentRepository(at: box.shop) == "sam/old-shop")
        #expect(try String(contentsOfFile: box.root + "/calls", encoding: .utf8).contains("repos/acme/corner-shop\n"))
        try await box.git("remote", "set-url", "origin", "git@gitlab.com:acme/corner-shop.git")
        #expect(await box.worker.currentRepository(at: box.shop) == nil)
        try await box.git("remote", "set-url", "origin", "git@github.com:acme/corner-shop.git")
        try stubGitHub(box, "Not Found", status: 1)
        #expect(await box.worker.currentRepository(at: box.shop) == nil)
    }

    @Test func neverForcesAPush() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        let path = try await worker.makeWorktree(for: box.project, name: "x").path
        try box.write("ours", to: "ours.txt", in: path)
        try await worker.commit(at: path, message: "Ours")
        try await worker.push(at: path)
        try await box.git("commit", "-q", "--amend", "-m", "Rewritten", in: path)
        try await box.git("config", "remote.origin.push", "+refs/heads/*:refs/heads/*")
        #expect(await message { try await worker.push(at: path) }?.contains("commits on origin that aren’t here") == true)
        #expect(try await box.git("log", "-1", "--format=%s", "redcar/x", in: box.root + "/origin.git") == "Ours")
        #expect(try await worker.shipPlan(for: agent(box, path: path)).unpushedCommits == ["Rewritten"])
    }

    @Test func explainsPushesThatCannotWork() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        try box.write("#!/bin/sh\necho 'Tests failed' >&2\nexit 1\n", to: ".git/hooks/pre-push")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.shop + "/.git/hooks/pre-push")
        #expect(await message { try await worker.push(at: box.shop) }?.contains("Tests failed") == true)
        try await box.git("remote", "set-url", "origin", "ssh://sam@127.0.0.1:1/x.git")
        #expect(await message { try await worker.push(at: box.shop) }?.hasPrefix("The push didn’t go through.") == true)
        try await box.git("remote", "remove", "origin")
        #expect(await message { try await worker.push(at: box.shop) }?.contains("no remote called origin") == true)
        try await box.git("switch", "-q", "--detach")
        #expect(await message { try await worker.push(at: box.shop) }?.contains("No branch is checked out") == true)
    }

    // MARK: The plan

    @Test func saysWhyShippingIsNotPossible() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        #expect(try await worker.shipPlan(for: agent(box, path: box.root)).problem == "Not a git repository")
        #expect(try await worker.shipPlan(for: agent(box, path: box.root + "/gone")).problem == "This folder no longer exists")
        try await box.git("switch", "-q", "--detach")
        #expect(try await worker.shipPlan(for: agent(box)).problem == "No branch is checked out here")
        try await box.git("switch", "-q", "-c", "other")
        try box.write("a\n", to: "list.txt")
        try await box.commitAll("A")
        try await box.git("switch", "-q", "main")
        try box.write("b\n", to: "list.txt")
        try await box.commitAll("B")
        _ = try? await box.git("merge", "-q", "other")
        #expect(try await worker.shipPlan(for: agent(box)).problem == "There are merge conflicts to resolve first")
        #expect(await message { try await worker.commit(at: box.shop, message: "x") }?.contains("merge conflicts") == true)
    }

    @Test func plansTheFirstPushOfANewRepository() async throws {
        let box = try GitSandbox()
        try await box.git("init", "-q", "--bare", box.root + "/origin.git", in: box.root)
        try await box.git("init", "-q", box.shop, in: box.root)
        try await box.git("remote", "add", "origin", "https://sam:t0ken@example.com/sam/corner-shop.git")
        try box.write("x", to: "a.txt")
        var plan = try await box.worker.shipPlan(for: agent(box))
        #expect(plan.branch == "main" && plan.uncommittedFiles == ["a.txt"] && plan.problem == nil)
        #expect(plan.remote == "https://example.com/sam/corner-shop.git")
        try await box.git("remote", "set-url", "origin", box.root + "/origin.git")
        try await box.worker.commit(at: box.shop, message: "First")
        plan = try await box.worker.shipPlan(for: agent(box))
        #expect(plan.unpushedCommits == ["First"])
        try await box.worker.push(at: box.shop)
        #expect(try await box.worker.shipPlan(for: agent(box)).unpushedCommits.isEmpty)
    }

    @Test func leadsTheTitleWithTheTicket() {
        let ticket = Agent.Reason.trigger(id: UUID(), name: "Implement tickets", event: "SHOP-148 moved to In Progress", url: nil)
        func title(_ title: String, _ reason: Agent.Reason, _ branch: String) -> String {
            GitWorker.title(for: Agent(title: title, reason: reason, state: .finished, activity: "", projectPath: "/"), branch: branch)
        }
        #expect(title("Take gift cards off", ticket, "redcar/shop-148") == "SHOP-148: Take gift cards off")
        #expect(title("SHOP-148 Take gift cards off", ticket, "redcar/shop-148") == "SHOP-148 Take gift cards off")
        #expect(title("Take gift cards off\nand more", ticket, "other") == "Take gift cards off")
        #expect(title("Take gift cards off", .person(device: nil), "redcar/shop-148") == "Take gift cards off")
    }

    @Test func fillsInTheRepositorysTemplate() async throws {
        let box = try await GitSandbox().makeShop()
        let url = URL(string: "https://example.com/browse/SHOP-148")!
        let agent = agent(box, outcome: "Gift cards come off the subtotal. I didn’t push it.", reason: .trigger(id: UUID(), name: "T", event: "SHOP-148", url: url))
        #expect(GitWorker.body(for: agent, subjects: ["B", "A"], template: nil) == "Gift cards come off the subtotal.\n\nFor \(url)")
        #expect(GitWorker.body(for: self.agent(box), subjects: ["B", "A"], template: nil) == "- A\n- B")
        #expect(GitWorker.pullRequestTemplate(in: box.shop) == nil)
        try box.write("## Checklist\n- [ ] Tests\n", to: ".github/PULL_REQUEST_TEMPLATE/only.md")
        #expect(try await box.worker.shipPlan(for: agent).suggestedBody == "Gift cards come off the subtotal.\n\nFor \(url)\n\n## Checklist\n- [ ] Tests")
        try box.write("## Ticket\r\n\r\n## What changed\r\n\r\n## Checklist\r\n- [ ] Tests\r\n", to: ".github/Pull_Request_Template.md")
        let filled = try await box.worker.shipPlan(for: self.agent(box, outcome: "Done.")).suggestedBody
        #expect(filled == "## Ticket\n\n## What changed\n\nDone.\n\n## Checklist\n- [ ] Tests")
    }

    @Test func leavesOutWhatIsOnlyTrueBeforeShipping() {
        func body(_ report: String) -> String { GitWorker.withoutTalkOfShipping(report) }
        #expect(body("""
            SIM-1 is done and committed as `cb65ccd` on `redcar/sim-1`. I did not push or open a PR.

            Gift cards come off the subtotal. I haven’t pushed it.

            - Changed `Cart.total`
            - The changes are committed

            ```
            git push  # not pushed
            ```
            Want me to open a pull request?
            """) == """
            Gift cards come off the subtotal.

            - Changed `Cart.total`

            ```
            git push  # not pushed
            ```
            """)
        let kept = [
            "The cache does not push stale rows to clients. Orders are committed in one transaction.",
            "Reviewers can’t see closed pull requests in the list any more.",
            "Fixed the outbox: an event was not pushed to the queue when it was full.",
            "I made sure an event isn’t pushed to the queue twice. Without a network nothing is pushed to the phone.",
            "All changes are committed in one transaction, so a crash can’t leave half an order.",
            "Customers can turn reminders off. You can now choose which push notifications to get.",
            "When you push the Save button, the order is stored.",
        ]
        #expect(kept.map(body) == kept)
        let dropped = [
            "Nothing was pushed.", "Not pushed yet.", "I have not committed or pushed anything.", "The branch isn’t pushed.", "It’s committed on `redcar/x`, but not pushed.",
            "All changes are committed.", "The work is committed in two commits.", "I committed the change.", "There is no PR yet.", "I haven’t opened a pull request.",
            "Ready to push when you are.", "Let me know if I should push it.", "You can push to origin now.", "When you’re ready, I can open a PR.", "The change was never pushed to origin.",
        ]
        #expect(dropped.filter { body($0) != "" } == [])
        #expect(body("The tests pass. Nothing was pushed. Refunds work.") == "The tests pass. Refunds work.")
    }

    // MARK: Pull requests

    /// Puts a `gh` in place that records how it was called and prints `answer`.
    private func stubGitHub(_ box: GitSandbox, _ answer: String, status: Int = 0) throws {
        try answer.write(toFile: box.root + "/answer", atomically: true, encoding: .utf8)
        try box.stub("gh", """
            { printf '%s\\n' "$@"; echo "--"; } >> "\(box.root)/calls"
            case "$*" in *--body-file=-*) cat > "\(box.root)/body";; esac
            if [ \(status) != 0 ]; then cat "\(box.root)/answer" >&2; exit \(status); fi
            cat "\(box.root)/answer"
            """)
    }

    private func pushedBranch(_ box: GitSandbox) async throws -> String {
        let path = try await box.worker.makeWorktree(for: box.project, name: "x").path
        try box.write("new", to: "new.txt", in: path)
        try await box.worker.commit(at: path, message: "New")
        try await box.worker.push(at: path)
        return path
    }

    @Test func opensAPullRequestWithTheTextUntouched() async throws {
        let box = try await GitSandbox().makeShop()
        let path = try await pushedBranch(box)
        try stubGitHub(box, "https://github.com/sam/corner-shop/pull/42\n")
        let title = "--web $(touch oops) \"it's\" @file", body = "@body\n`ticks` $HOME\n\n- [ ] é"
        let made = try await box.worker.openPullRequest(at: path, title: title, body: body, draft: true)
        #expect(made == Agent.PullRequest(number: 42, url: URL(string: "https://github.com/sam/corner-shop/pull/42")!, state: .draft))
        #expect(box.read("calls", in: box.root) == "pr\ncreate\n--base=main\n--title=\(title)\n--body-file=-\n--draft\n--\n")
        #expect(box.read("body", in: box.root) == body)
        #expect(!box.exists(path + "/oops"))
    }

    @Test func refusesAPullRequestWithoutPushedWork() async throws {
        let box = try await GitSandbox().makeShop()
        try stubGitHub(box, "https://github.com/sam/corner-shop/pull/42\n")
        let worker = box.worker
        let open = { (path: String, title: String) in await message { _ = try await worker.openPullRequest(at: path, title: title, body: "", draft: true) } }
        #expect(await open(box.shop, "T")?.contains("needs a branch of its own") == true)
        let path = try await worker.makeWorktree(for: box.project, name: "x").path
        #expect(await open(path, " ") == "Give the pull request a title first.")
        #expect(await open(path, "T")?.hasPrefix("Push the branch first") == true)
        try await worker.push(at: path)
        try box.write("new", to: "new.txt", in: path)
        try await worker.commit(at: path, message: "New")
        #expect(await open(path, "T")?.hasPrefix("Push the branch first") == true)
        #expect(!box.exists(box.root + "/calls"))
    }

    @Test func explainsWhatGitHubSaid() async throws {
        let box = try await GitSandbox().makeShop()
        let path = try await pushedBranch(box)
        let worker = box.worker
        let open = { await message { _ = try await worker.openPullRequest(at: path, title: "T", body: "", draft: false) } }
        #expect(await open()?.contains("brew install gh") == true)
        try stubGitHub(box, "To get started with GitHub CLI, please run:  gh auth login", status: 4)
        #expect(await open()?.hasPrefix("Sign in to GitHub first") == true)
        // Signing in again wouldn't help.
        try stubGitHub(box, "none of the git remotes configured for this repository point to a known GitHub host. To tell gh about a new GitHub host, please use `gh auth login`", status: 1)
        #expect(await open()?.hasPrefix("This project’s origin isn’t on GitHub") == true)
        try stubGitHub(box, "pull request create failed: No commits between main and redcar/x", status: 1)
        #expect(await open() == "GitHub didn’t create the pull request.\n\npull request create failed: No commits between main and redcar/x")
    }

    @Test func readsPullRequestsForManyBranchesInOneCall() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("remote", "set-url", "origin", "git@github.com:sam/corner-shop.git")
        try stubGitHub(box, String(decoding: GitSandbox.fixture("pull-requests.json"), as: UTF8.self))
        let branches = ["redcar/a", "redcar/b", "redcar/c", "redcar/d", "redcar/e", "redcar/f"]
        let found = await box.worker.pullRequests(project: box.shop, branches: branches.reversed() + ["main", "redcar/a", ""])
        func url(_ number: Int) -> URL { URL(string: "https://github.com/sam/corner-shop/pull/\(number)")! }
        #expect(found == [
            "redcar/a": .init(number: 12, url: url(12), state: .draft, checks: .running, review: .waiting),
            // The newest is from a stranger's fork; the next is closed; an open one beats it.
            "redcar/b": .init(number: 19, url: url(19), state: .open, checks: .passed, review: .approved),
            "redcar/c": .init(number: 7, url: url(7), state: .merged, checks: .failed, review: .changesRequested),
            "redcar/e": .init(number: 8, url: url(8), state: .open),
        ])
        let calls = box.read("calls", in: box.root) ?? ""
        #expect(calls.components(separatedBy: "--\n").count == 2)
        for (index, branch) in branches.enumerated() { #expect(calls.contains("b\(index)=\(branch)\n")) }
        #expect(!calls.contains("=main\n") && !calls.contains("--hostname"))
    }

    @Test func forgetsAMergedPullRequestOnceThereIsNewWork() async throws {
        let box = try await GitSandbox().makeShop()
        let path = try await pushedBranch(box)
        let head = try await box.git("rev-parse", "HEAD", in: path)
        let answer = String(decoding: try GitSandbox.fixture("pull-requests.json"), as: UTF8.self)
            .replacing("5555555555555555555555555555555555555555", with: head).replacing("\"b0\":", with: "\"x\":").replacing("\"b2\":", with: "\"b0\":")
        try stubGitHub(box, answer)
        try await box.git("remote", "set-url", "origin", "https://github.com/sam/corner-shop")
        #expect(await box.worker.pullRequests(project: box.shop, branches: ["redcar/x"])["redcar/x"]?.state == .merged)
        try box.write("newer", to: "new.txt", in: path)
        try await box.commitAll("Newer", in: path)
        #expect(await box.worker.pullRequests(project: box.shop, branches: ["redcar/x"]).isEmpty)
    }

    @Test func givesNothingWhenGitHubCannotBeRead() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = box.worker
        #expect(await worker.pullRequests(project: box.shop, branches: ["redcar/a"]).isEmpty)
        for (answer, status) in [("not json", 0), ("", 0), ("[]", 0), (String(decoding: try GitSandbox.fixture("not-found.json"), as: UTF8.self), 1)] {
            try stubGitHub(box, answer, status: status)
            #expect(await worker.pullRequests(project: box.shop, branches: ["redcar/a"]).isEmpty)
        }
        #expect(await worker.pullRequests(project: box.root, branches: ["redcar/a"]).isEmpty)
        #expect(await worker.pullRequests(project: box.shop, branches: []).isEmpty)
    }

    @Test(arguments: [
        ("git@github.com:sam/shop.git", "github.com", "sam", nil),
        ("https://github.com/Sam/shop", "github.com", "Sam", nil),
        ("ssh://git@ssh.github.com:443/sam/shop.git", "ssh.github.com", "sam", nil),
        ("work:sam/shop.git", "work", "sam", nil),
        ("https://sam:t0k@git.example.com/team/shop.git", "git.example.com", "team", "git.example.com"),
    ] as [(String, String, String, String?)])
    func readsRemoteAddresses(remote: String, host: String, owner: String, enterprise: String?) throws {
        let address = try #require(GitHubAddress(remote))
        #expect(address.host == host && address.owner == owner && address.enterpriseHost == enterprise)
    }

    @Test func remotesOnDiskHaveNoOwnerToMatch() {
        #expect(GitHubAddress("git@github.com:acme/web.site.git")?.name == "web.site" && GitHubAddress("https://github.com/acme/web/")?.name == "web")
        #expect(GitHubAddress("nonsense") == nil)
        #expect(GitHubAddress("") == nil)
        #expect(GitHubAddress("/Users/sam/origin.git") == nil)
    }
}
#endif
