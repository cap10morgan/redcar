#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct GitHubRepositoriesTests {
    private func repositories(_ box: GitSandbox) -> GitHubRepositories { GitHubRepositories(environment: box.environment, home: box.root) }

    /// Puts a `gh` in place that writes down its arguments and then does what `script` says.
    private func stub(_ box: GitSandbox, _ script: String) throws {
        try box.stub("gh", "ROOT='\(box.root)'\nprintf '%s ' \"$@\" >> \"$ROOT/calls\"; echo >> \"$ROOT/calls\"\n\(script)")
    }

    private func calls(_ box: GitSandbox) -> [String] {
        (box.read("calls", in: box.root) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func names(in folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }

    // MARK: On this Mac

    private func makeClone(_ box: GitSandbox, _ path: String, origin: String, usedAt date: Date) async throws {
        try await box.git("init", "-q", box.root + "/" + path, in: box.root)
        try await box.git("remote", "add", "origin", origin, in: box.root + "/" + path)
        for file in ["index", "HEAD"] {
            let file = "\(box.root)/\(path)/.git/\(file)"
            if !box.exists(file) { FileManager.default.createFile(atPath: file, contents: nil) }
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
        }
    }

    @Test func findsWholeClonesTheBestFirst() async throws {
        let box = try await GitSandbox().makeShop()
        let now = Date.now
        try await makeClone(box, "code/shop-old", origin: "git@github.com:acme/shop.git", usedAt: now - 500)
        try await makeClone(box, "code/shop-new", origin: "https://github.com/acme/shop", usedAt: now - 100)
        try await makeClone(box, "code/Shop", origin: "https://token@github.com/acme/shop.git", usedAt: now - 9000)
        try await box.git("remote", "add", "a-fork", "git@github.com:sam/shop.git", in: box.root + "/code/Shop")
        try await makeClone(box, "code/elsewhere", origin: "https://gitlab.com/acme/elsewhere.git", usedAt: now - 200)
        // None of these is a clone of its own.
        try await box.git("worktree", "add", "-q", "-b", "x", box.root + "/code/shop-worktree")
        try box.write("x", to: "code/plain/readme", in: box.root)
        try FileManager.default.createDirectory(atPath: box.root + "/code/broken/.git", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: box.root + "/code/link", withDestinationPath: box.shop)
        try await makeClone(box, "code/.redcar-clone-\(UUID().uuidString)", origin: "git@github.com:acme/half.git", usedAt: now)

        let found = await repositories(box).clones(in: [box.root + "/code", box.root + "/code/", box.root + "/missing"])
        #expect(found.map { ($0.path as NSString).lastPathComponent } == ["elsewhere", "Shop", "shop-new", "shop-old", "broken"])
        #expect(found.contains(LocalClone(path: box.root + "/code/Shop", repositories: ["acme/shop", "sam/shop"])))
        #expect(found.first { $0.path.hasSuffix("elsewhere") }?.repositories == ["gitlab.com/acme/elsewhere"])
    }

    @Test func aBrokenCloneIsNotTakenForTheRepositoryAroundIt() async throws {
        let box = try GitSandbox()
        try await makeClone(box, "code", origin: "git@github.com:sam/everything.git", usedAt: .now)
        try FileManager.default.createDirectory(atPath: box.root + "/code/broken/.git", withIntermediateDirectories: true)
        #expect(await repositories(box).clones(in: [box.root + "/code"]) == [LocalClone(path: box.root + "/code/broken", repositories: [])])
    }

    @Test func looksIntoGuardedFoldersOnlyWhenTold() async throws {
        let box = try GitSandbox()
        for folder in ["Documents", "Documents/shop", "tools"] { try await makeClone(box, folder, origin: "git@github.com:acme/shop.git", usedAt: .now) }
        #expect(await repositories(box).clones(in: [box.root]).map(\.path) == [box.root + "/tools"])
        #expect(await repositories(box).clones(in: [box.root + "/Documents"]).map(\.path) == [box.root + "/Documents/shop"])
    }

    // MARK: On GitHub

    private func entry(_ name: String, about: String? = nil, archived: Bool = false) -> [String: Any] {
        ["full_name": name, "description": about ?? NSNull(), "archived": archived, "private": true]
    }

    /// Answers each page with its file, and the search with another.
    private func stubLists(_ box: GitSandbox, pages: [[[String: Any]]], search: String = "{}") throws {
        for (i, page) in pages.enumerated() { try box.write(JSONSerialization.data(withJSONObject: page), to: "page\(i + 1)", in: box.root) }
        try box.write(search, to: "search", in: box.root)
        try stub(box, """
        case "$*" in
        *graphql*) cat > "$ROOT/query"; cat "$ROOT/search";;
        *) sleep 0.2; cat "$ROOT/page${2##*page=}";;
        esac
        """)
    }

    @Test func listsWhatTheAccountReachesOnceForEveryone() async throws {
        let box = try GitSandbox()
        let first = [entry("acme/shop", about: "The shop\nand more"), entry("acme/attic", archived: true), ["full_name": 5]] + (0..<97).map { entry("acme/r\($0)") }
        try stubLists(box, pages: [first, [entry("sam/dotfiles")]])
        let github = repositories(box)
        async let one = github.reachable()
        async let two = github.reachable()
        let (a, b) = try await (one, two)
        #expect(a == b && a.count == 99)
        #expect(a.first == Repository(name: "acme/shop", about: "The shop and more") && a.last == Repository(name: "sam/dotfiles"))
        #expect(try await github.reachable() == a)
        #expect(calls(box).count == 2)
        #expect(calls(box).first?.contains("affiliation=owner,collaborator,organization_member&sort=pushed") == true)
    }

    @Test func aFailedListIsAskedForAgain() async throws {
        let box = try GitSandbox()
        let github = repositories(box)
        #expect(await message { _ = try await github.reachable() } == GitHubClient.notInstalled)
        try stub(box, "echo 'To get started with GitHub CLI, please run:  gh auth login' >&2; exit 4")
        #expect(await message { _ = try await github.reachable() } == GitHubClient.signedOut)
        try stubLists(box, pages: [[entry("acme/shop")]])
        #expect(try await github.reachable().map(\.name) == ["acme/shop"])
    }

    @Test(arguments: [
        (#""private":false,"permissions":{"pull":true,"push":false,"admin":false}"#, false),
        (#""private":false"#, false),
        (#""private":true,"permissions":{"pull":true}"#, true),
        (#""private":false,"permissions":{"pull":true,"triage":true}"#, true),
        (#""private":false,"permissions":{"admin":true}"#, true),
    ])
    func knowsWhatTheUserWasGivenAccessTo(json: String, isTheUsers: Bool) async throws {
        let box = try GitSandbox()
        try stub(box, #"echo '{"full_name":"acme/new-shop","description":null,\#(json)}'"#)
        #expect(try await repositories(box).facts("acme/shop") == RepositoryFacts(name: "acme/new-shop", about: "", isTheUsers: isTheUsers))
        #expect(calls(box) == ["api repos/acme/shop"])
    }

    @Test(arguments: [
        ("gh: Not Found (HTTP 404)", 1, "There is no repository acme/lesson on GitHub, or your account can’t see it."),
        ("please run:  gh auth login", 4, GitHubClient.signedOut),
        // The name of this one has “sso” in it.
        (#"Get "https://api.github.com/repos/acme/lesson": dial tcp: lookup api.github.com: no such host"#, 1, "Couldn’t reach GitHub. Try again in a moment."),
        ("gh: Resource protected by organization SAML enforcement. (HTTP 403)", 1, "Your GitHub login needs your organization’s approval. Run “gh auth refresh” in Terminal and allow it."),
        ("gh: API rate limit exceeded (HTTP 403)", 1, "GitHub’s hourly limit is used up. Try again later."),
        ("gh: Repository access blocked (HTTP 451)", 1, "GitHub said no: Repository access blocked (HTTP 451)"),
    ])
    func saysWhyThereAreNoFacts(printed: String, status: Int, words: String) async throws {
        let box = try GitSandbox()
        try box.write(printed, to: "error", in: box.root)
        try stub(box, "cat \"$ROOT/error\" >&2; exit \(status)")
        #expect(await message { _ = try await repositories(box).facts("acme/lesson") } == words)
    }

    /// Only that is worth trying again in a moment.
    @Test(arguments: [("dial tcp: lookup api.github.com: no such host", true), ("gh: Not Found (HTTP 404)", false), ("gh: API rate limit exceeded (HTTP 403)", false)])
    func tellsWhenNobodyAnswered(printed: String, isOffline: Bool) async throws {
        let box = try GitSandbox(), github = repositories(box)
        try stub(box, "echo '\(printed)' >&2; exit 1")
        for ask in [{ _ = try await github.reachable() }, { _ = try await github.facts("acme/shop") }] as [() async throws -> Void] {
            do {
                try await ask()
                Issue.record("Nothing went wrong")
            } catch {
                #expect((error as? CheckFailure)?.isOffline ?? false == isOffline && (isOffline || error is HostError))
            }
        }
    }

    @Test func findsWhereATicketIsMentioned() async throws {
        let box = try GitSandbox()
        let nodes = ["acme/tools", "acme/shop", nil, "acme/shop", "sam/notes"].map { $0.map { #"{"repository":{"nameWithOwner":"\#($0)"}}"# } ?? "{}" }.joined(separator: ",")
        try stubLists(box, pages: [[entry("acme/shop"), entry("sam/notes"), entry("acme/tools")]], search: #"{"data":{"search":{"nodes":[\#(nodes)]}}}"#)
        let github = repositories(box)
        #expect(await github.mentioning("SHOP-148\" repo:evil/x\\\n") == ["acme/shop": 2, "acme/tools": 1, "sam/notes": 1])
        let sent = try #require(try JSONSerialization.jsonObject(with: Data((box.read("query", in: box.root) ?? "").utf8)) as? [String: Any])
        #expect((sent["variables"] as? [String: String])?["q"] == #""SHOP-148 repo:evil/x" is:pr user:acme user:sam"#)
        let before = calls(box).count
        #expect(await github.mentioning(" \"-\" ") == [:])
        #expect(calls(box).count == before)
    }

    @Test func knowsWhatTheUserLastWorkedOn() async throws {
        let box = try GitSandbox(), github = repositories(box)
        #expect(await github.recentWork() == [:])
        let nodes = [("Sort the cart", "acme/shop"), ("Bump\\nthe linter", "acme/tools"), ("Save the cart", "acme/shop")].map { #"{"title":"\#($0)","repository":{"nameWithOwner":"\#($1)"}}"# }
        try stubLists(box, pages: [], search: #"{"data":{"search":{"nodes":[\#((nodes + ["{}"]).joined(separator: ","))]}}}"#)
        #expect(await github.recentWork() == ["acme/shop": ["Sort the cart", "Save the cart"], "acme/tools": ["Bump the linter"]])
        // It is asked for with every ticket, and changes slowly.
        let before = calls(box).count
        _ = await github.recentWork()
        #expect(calls(box).count == before)
    }

    @Test func aReadmeBeginsWithItsWords() throws {
        let box = try GitSandbox(), folder = box.root
        #expect(Readme.beginning(in: folder) == "" && Readme.beginning(in: folder + "/none") == "")
        try box.write("<!-- a\nnote -->\n# Corner shop\n\n[![CI](https://example.com/a.svg)](https://example.com)\n<img src=\"x\">\n\nThe [storefront](https://example.com) of Sam’s shop.\n", to: "README.md", in: box.root)
        try box.write("Der Laden", to: "README.de.md", in: box.root)
        #expect(Readme.beginning(in: folder) == "Corner shop The storefront of Sam’s shop.")
        #expect(Readme.beginning(in: folder, limit: 11).hasPrefix("Corner"))
        // A link could lead to any file of the user's.
        try FileManager.default.removeItem(atPath: folder + "/README.md")
        try FileManager.default.removeItem(atPath: folder + "/README.de.md")
        try box.write("secret", to: "key", in: box.root)
        try FileManager.default.createSymbolicLink(atPath: folder + "/README.md", withDestinationPath: folder + "/key")
        #expect(Readme.beginning(in: folder) == "")
    }

    @Test func nothingIsMentionedWhenGitHubCannotSay() async throws {
        let box = try GitSandbox()
        #expect(await repositories(box).mentioning("SHOP-148") == [:])
        try stubLists(box, pages: [[entry("acme/shop")]], search: #"{"errors":[{"message":"Something went wrong"}]}"#)
        #expect(await repositories(box).mentioning("SHOP-148") == [:])
    }

    // MARK: Cloning

    /// A sandbox whose `gh` clones `origin.git`, after doing what `first` says. `$4` is the new folder.
    private func cloning(_ first: String = "", config: String = GitSandbox.plain) async throws -> GitSandbox {
        let box = try await GitSandbox(config: config).makeShop()
        try stub(box, "env > \"$ROOT/env\"\n\(first)\nexec git clone \"$ROOT/origin.git\" \"$4\" \"${@:6}\"")
        return box
    }

    @Test func clonesIntoTheFirstFreeName() async throws {
        let box = try await cloning()
        let code = box.root + "/new/code", github = repositories(box)
        #expect(try await github.clone("acme/shop", into: code) == code + "/shop")
        #expect(box.read("list.txt", in: code + "/shop") == "one\ntwo\nthree\n")
        #expect(try await box.git("status", "--porcelain", in: code + "/shop") == "")
        #expect(try await github.clone("acme/shop", into: code) == code + "/acme-shop")
        try box.write("mine", to: "SHOP-2", in: code)
        #expect(try await github.clone("acme/shop", into: code) == code + "/shop-3")
        #expect(names(in: code) == ["SHOP-2", "acme-shop", "shop", "shop-3"] && box.read("SHOP-2", in: code) == "mine")
        #expect(calls(box)[0].wholeMatch(of: /repo clone acme\/shop \/.*\/new\/code\/\.redcar-clone-[0-9A-F-]{36} -- --no-recurse-submodules/) != nil)
    }

    /// Claude Code follows what a ".claude" says in every folder beside it.
    @Test func aNameThatMeansSomethingToProgramsIsChanged() async throws {
        let box = try await cloning()
        #expect(try await repositories(box).clone("acme/.claude", into: box.root + "/code") == box.root + "/code/acme-.claude")
    }

    @Test func leavesAFolderAloneThatAppearsMeanwhile() async throws {
        let box = try await cloning("mkdir \"$ROOT/shop\"")
        #expect(try await repositories(box).clone("acme/shop", into: box.root) == box.root + "/acme-shop")
        #expect(names(in: box.root + "/shop") == [])
    }

    @Test(arguments: ["acme", "-u/shop", "acme/..", "acme/--upload-pack=x", "https://github.com/acme/shop", ""])
    func clonesNothingButARepository(name: String) async throws {
        let box = try await cloning()
        #expect(await message { _ = try await repositories(box).clone(name, into: box.root + "/code") }?.contains("isn’t the name of a GitHub repository") == true)
        #expect(!box.exists(box.root + "/calls") && !box.exists(box.root + "/code"))
    }

    @Test func neverAsksForAnything() async throws {
        let box = try await cloning()
        _ = try await repositories(box).clone("acme/shop", into: box.root + "/code")
        let environment = Set((box.read("env", in: box.root) ?? "").split(separator: "\n").map(String.init))
        #expect(environment.isSuperset(of: ["GIT_TERMINAL_PROMPT=0", "GIT_ASKPASS=/usr/bin/false", "SSH_ASKPASS=/usr/bin/false", "SSH_ASKPASS_REQUIRE=force", "GH_PROMPT_DISABLED=1", "GH_HOST=github.com"]))
        #expect(environment.contains("GIT_SSH_COMMAND=ssh -o ServerAliveInterval=15"))
    }

    @Test(arguments: ["[core]\n sshCommand = ssh -i ~/.ssh/work", "[includeIf \"gitdir:~/work/\"]\n path = work.gitconfig"])
    func keepsTheUsersOwnWayOfCallingSSH(config: String) async throws {
        let box = try await cloning(config: GitSandbox.plain + "\n" + config + "\n")
        _ = try await repositories(box).clone("acme/shop", into: box.root + "/code")
        #expect(box.read("env", in: box.root)?.contains("GIT_SSH_COMMAND") == false)
    }

    @Test(arguments: [
        ("GraphQL: Could not resolve to a Repository with the name 'acme/shop'. (repository)", 1, "There is no repository acme/shop on GitHub, or your account can’t see it."),
        ("To get started with GitHub CLI, please run:  gh auth login", 4, GitHubClient.signedOut),
        ("error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com", 1, "Couldn’t reach GitHub. Try again in a moment."),
        ("Cloning into '$4'...\nfatal: unable to access 'https://x:secret@github.com/acme/shop.git/': Could not resolve host: github.com\nfailed to run git: exit status 128", 1, "Couldn’t reach GitHub. Try again in a moment."),
        ("Cloning into '$4'...\ngit@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.\nfailed to run git: exit status 128", 1, "The reason given: git@github.com: Permission denied (publickey)."),
        ("Cloning into '$4'...\nWarning: Permanently added 'github.com' to the list of known hosts.\n/Users/sam/.ssh/config: line 3: Bad configuration option: usekeychain\n/Users/sam/.ssh/config: terminating, 1 bad configuration options\nfatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.", 1, "The reason given: /Users/sam/.ssh/config: line 3: Bad configuration option: usekeychain"),
        ("Cloning into '$4'...\nfatal: cannot write to '$4/x' with ghp_abcdefghijklmnop1234 from https://x:secret@github.com/acme/shop\nfailed to run git: exit status 128", 1, "The reason given: cannot write to 'the new folder/x' with … from https://github.com/acme/shop"),
        ("", 7, "The reason given: gh ended with exit code 7."),
    ])
    func saysWhyACloneFailedAndLeavesNothing(printed: String, status: Int, words: String) async throws {
        let box = try await cloning("mkdir \"$4\"; echo x > \"$4/part\"\ncat >&2 <<END\n\(printed)\nEND\nexit \(status)")
        #expect(await message { _ = try await repositories(box).clone("acme/shop", into: box.root + "/code") } == words)
        #expect(!box.exists(box.root + "/code"))
        try FileManager.default.createDirectory(atPath: box.root + "/mine", withIntermediateDirectories: true)
        _ = await message { _ = try await repositories(box).clone("acme/shop", into: box.root + "/mine") }
        #expect(box.exists(box.root + "/mine") && names(in: box.root + "/mine") == [])
    }

    @Test func cancellingEndsEverythingAndLeavesNothing() async throws {
        let box = try await cloning("mkdir \"$4\"; echo x > \"$4/part\"; sleep 60 & echo $! > \"$ROOT/pid.new\"; mv \"$ROOT/pid.new\" \"$ROOT/pid\"; wait")
        let github = repositories(box), code = box.root + "/code"
        let cloning = Task { try await github.clone("acme/shop", into: code) }
        for _ in 0..<400 where !box.exists(box.root + "/pid") { try await Task.sleep(for: .milliseconds(50)) }
        let pid = try #require(pid_t((box.read("pid", in: box.root) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
        cloning.cancel()
        await #expect(throws: CancellationError.self) { try await cloning.value }
        #expect(!box.exists(code))
        // It has ended, but the system may take a moment to clear it away.
        for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(kill(pid, 0) != 0)
    }

    @Test func removesOnlyItsOwnOldLeftovers() async throws {
        let box = try await cloning()
        let code = box.root + "/code"
        func make(_ name: String, daysOld: Double) throws {
            try box.write("x", to: name + "/file", in: code)
            try FileManager.default.setAttributes([.creationDate: Date.now - daysOld * 86_400], ofItemAtPath: code + "/" + name)
        }
        let old = ".redcar-clone-" + UUID().uuidString, fresh = ".redcar-clone-" + UUID().uuidString
        try make(old, daysOld: 2)
        try make(fresh, daysOld: 0.5)
        try make(".redcar-clone-notes", daysOld: 2)
        try make("tools", daysOld: 2)
        _ = try await repositories(box).clone("acme/shop", into: code)
        #expect(Set(names(in: code)) == [fresh, ".redcar-clone-notes", "tools", "shop"])
        // A repository can't get itself a name that would have it removed.
        #expect(try await repositories(box).clone("acme/" + old, into: code) == code + "/acme-" + old)
    }
}
#endif
