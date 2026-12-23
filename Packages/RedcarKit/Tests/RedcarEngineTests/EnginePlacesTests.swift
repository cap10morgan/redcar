#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

/// Agents that are made without a folder: how it is found, asked for or cloned.
@MainActor
@Suite struct EnginePlacesTests {
    private func trigger(_ place: String = "", prompt: String = "say Done", asksFirst: Bool = false, mode: PermissionMode = .acceptEdits, when: Trigger.Condition = .jira(query: "x")) -> Trigger {
        Trigger(name: "Tickets", isOn: true, when: when, then: .startAgent(AgentPlan(prompt: prompt, projectPath: place, permissionMode: mode, usesWorktree: false, asksFirst: asksFirst)))
    }

    private func ticket(_ number: Int = 148, repo: String? = nil) -> TriggerEvent {
        var fields = ["key": "SHOP-\(number)", "details": "It loses items."]
        fields["repo"] = repo
        return TriggerEvent(id: "SHOP-\(number)", title: "Fix the cart", url: URL(string: "https://acme.example.com/browse/SHOP-\(number)"), fields: fields, summary: "SHOP-\(number) is In Progress")
    }

    /// Fires it, and returns the agent that comes of it.
    private func fire(_ host: TestHost, _ trigger: Trigger, _ event: TriggerEvent) throws -> Agent.ID {
        let before = Set(host.engine.state.agents.map(\.id))
        host.watcher.onFire?(trigger, event)
        return try #require(host.engine.state.agents.first { !before.contains($0.id) }).id
    }

    private func question(_ host: TestHost, _ id: Agent.ID) -> Agent.PlaceQuestion? {
        if case .place(let question)? = host.agent(id).request?.kind { question } else { nil }
    }

    private func notes(_ host: TestHost, _ id: Agent.ID) async throws -> [String] {
        try await host.transcript(id).compactMap { if case .note(let text) = $0.kind { text } else { nil } }
    }

    private func recent(_ host: TestHost, _ kind: Activity.Kind) -> [String] { host.engine.state.recent.filter { $0.kind == kind }.map(\.text).reversed() }

    /// Nothing may look at the files of an agent without a folder.
    private func checkFolders(_ host: TestHost, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(host.git.behaviour.folders.filter { !$0.hasPrefix("/") } == [], sourceLocation: sourceLocation)
    }

    // MARK: Finding

    /// As on a Mac where nobody has added a project yet.
    @Test func aTicketFindsItsProjectAmongTheClones() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/corner-shop", "sam/corner-shop")
            try host.checkout("home/dev/website", "acme/website")
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools", about: "Odds and ends"), Repository(name: "sam/corner-shop", about: "Sells things")] }
            host.chooser.set { $0.place = "corner-shop"; $0.isHeld = true }
            let trigger = try await host.add(trigger())
            let id = try fire(host, trigger, ticket())
            #expect(host.agent(id).state == .queued && host.agent(id).activity == "Finding its project" && host.agent(id).projectPath == "")
            host.chooser.set { $0.isHeld = false }
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == shop && host.agent(id).workingPath == shop)
            #expect(host.agent(id).projectReason == "The ticket is about the cart.")
            #expect(try await notes(host, id) == ["Redcar chose corner-shop: The ticket is about the cart."])
            try await host.wait("the project") { host.engine.state.projects.map(\.path) == [shop] }
            #expect(host.repositories.behaviour.cloned.isEmpty)
            let prompt = try #require(host.chooser.behaviour.prompts.first)
            #expect(prompt.contains("corner-shop (sam/corner-shop) – Sells things") && prompt.contains(": acme/tools – Odds and ends") && prompt.contains("key: SHOP-148"))
            // A clone on this Mac isn't listed as a repository again.
            #expect(prompt.matches(of: /sam\/corner-shop/).count == 1)
            checkFolders(host)
        }
    }

    @Test func whatIsKnownIsNotJudged() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.git.set { $0.repositories = [host.project: ["acme/shop"]] }
            let website = try host.checkout("website", "acme/website")
            let pinned = try await host.add(trigger(host.project)), named = try await host.add(trigger("acme/website")), open = try await host.add(trigger())
            let places = [try fire(host, pinned, ticket(1, repo: "acme/website")), try fire(host, named, ticket(2)), try fire(host, open, ticket(3, repo: "Acme/Shop")), try fire(host, open, ticket(4, repo: "acme/website"))]
            for id in places { try await host.wait(id, .finished) }
            #expect(places.map { host.agent($0).projectPath } == [host.project, website, host.project, website])
            #expect(places.allSatisfy { host.agent($0).projectReason == nil })
            #expect(host.chooser.behaviour.prompts.isEmpty && host.repositories.behaviour.cloned.isEmpty)
        }
    }

    @Test func aMomentInAnAgentsLifeStaysInItsProject() async throws {
        try await withHost(TestHost()) { host in
            try await host.add(trigger(when: .agent(.init(moment: .finishes))))
            let first = try await host.start("say Hello")
            try await host.wait("the second") { host.engine.state.agents.count == 2 && host.engine.state.agents.allSatisfy { $0.state == .finished } }
            let second = try #require(host.engine.state.agents.first { $0.id != first })
            #expect(second.projectPath == host.project && second.projectReason == nil && host.chooser.behaviour.prompts.isEmpty)
        }
    }

    @Test func aScheduleGoesWhereItWasSentBefore() async throws {
        try await withHost(TestHost()) { host in
            let trigger = try await host.add(trigger(when: .schedule(.init(hour: 9, minute: 0))))
            let event = TriggerEvent(id: "2026-12-23", title: "Tickets", summary: "Scheduled for 9:00")
            let first = try fire(host, trigger, event)
            try await host.wait(first, .waiting)
            try await host.reply(first, .start(in: .folder(host.project)))
            try await host.wait(first, .finished)
            #expect(host.agent(first).projectReason == "You chose it.")
            let asked = host.chooser.behaviour.prompts.count
            let second = try fire(host, trigger, event)
            try await host.wait(second, .finished)
            #expect(host.agent(second).projectPath == host.project && host.agent(second).projectReason == "It’s the one you picked for this trigger before.")
            #expect(host.chooser.behaviour.prompts.count == asked)
            // Something else to do may belong somewhere else.
            var other = trigger
            other.then = .startAgent(AgentPlan(prompt: "say Something else", projectPath: "", usesWorktree: false))
            try await host.add(other)
            try await host.wait(try fire(host, other, event), .waiting)
            #expect(host.chooser.behaviour.prompts.count == asked + 1)
            try await host.add(trigger)
            // Gone, so it has to be found again.
            try FileManager.default.removeItem(atPath: host.project)
            try await host.wait(try fire(host, trigger, event), .waiting)
        }
    }

    /// Names alone don't tell an app from its successor.
    @Test func claudeLearnsWhatEachProjectIsAndWhatIsDoneThere() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            try Data("# The shop\nSells mugs.".utf8).write(to: URL(filePath: host.project + "/README.md"))
            host.git.set { $0.repositories[host.project] = ["acme/shop"] }
            host.repositories.set {
                $0.reachable = [Repository(name: "acme/shop"), Repository(name: "acme/tools", about: "Odds and ends")]
                $0.recentWork = ["Acme/Shop": ["Sort the cart"], "acme/tools": ["Bump the linter"]]
                $0.mentioning = ["SHOP-148": ["acme/shop": 2]]
            }
            host.chooser.set { $0.place = "shop" }
            try await host.wait(try fire(host, try await host.add(trigger()), ticket()), .finished)
            let prompt = try #require(host.chooser.behaviour.prompts.first)
            #expect(prompt.contains("shop (acme/shop) [pull requests that mention SHOP-148: 2]\n    its README begins: The shop Sells mugs.\n    the user’s latest pull requests there: Sort the cart\n"))
            #expect(prompt.contains("acme/tools – Odds and ends\n    the user’s latest pull requests there: Bump the linter\n"))
        }
    }

    @Test func aPersonIsAskedRatherThanGuessing() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.chooser.set { $0.place = "shop"; $0.isUnsure = true }
            let trigger = try await host.add(trigger(prompt: "say {{details}}"))
            let id = try fire(host, trigger, ticket())
            try await host.wait(id, .waiting)
            #expect(question(host, id) == .init(prompt: "say It loses items.", why: "Redcar isn’t sure which project this belongs in.", suggestions: [.init(.folder(host.project), detail: "The ticket is about the cart.")]))
            #expect(host.agent(id).activity == "Which project should this be in?" && host.agent(id).projectReason == nil && host.agent(id).projectPath == "")
            #expect(recent(host, .asked) == ["SHOP-148 Fix the cart needs to know which project to work in"])
            for reply in [Reply.allow, .allowAlways, .text("the shop"), .start(in: .folder("/no/such/folder")), .start(in: .repository("../etc"))] {
                await #expect(throws: HostError.self) { try await host.reply(id, reply) }
            }
            await #expect(throws: HostError.self) { try await host.say(id, "go") }
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.loadChanges(id, .uncommitted)) }
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.searchFiles(folder: "", query: "a")) }
            #expect(host.agent(id).state == .waiting && host.launches.isEmpty)
            try await host.reply(id, .start(in: .folder(host.project)))
            try await host.wait(id, .finished)
            #expect(host.said == ["say It loses items."])
            #expect(recent(host, .answered) == ["You chose shop for SHOP-148 Fix the cart"])

            // What was said is remembered, also after a restart.
            host.chooser.set { $0.isUnsure = false }
            try await host.wait(try fire(host, trigger, ticket(149)), .finished)
            #expect(host.chooser.behaviour.prompts.last?.contains("- SHOP-148 Fix the cart (same trigger): 1") == true)
            host.engine.disk.flush()
            let saved = try #require(Storage(root: host.root.appending(path: "store")).load([PlaceChoice].self, "choices.json"))
            #expect(saved.count == 1 && saved[0].jiraProject == "SHOP" && saved[0].trigger == trigger.id && saved[0].place == host.project && saved[0].insteadOf == nil)
            checkFolders(host)
        }
    }

    @Test func withoutClaudeOrGitHubAPersonIsAsked() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.chooser.set { $0.problem = "Claude Code isn’t signed in." }
            host.repositories.set { $0.offline = 100 }
            let id = try fire(host, try await host.add(trigger()), ticket())
            try await host.wait(id, .waiting)
            #expect(question(host, id)?.suggestions == [])
            #expect(question(host, id)?.why == "Redcar couldn’t ask Claude which project this belongs in. Claude Code isn’t signed in. GitHub couldn’t say which repositories you have. Couldn’t reach GitHub.")
            #expect(host.chooser.behaviour.prompts.count == 3)
        }
    }

    @Test func aMomentWithoutANetworkIsWaitedOut() async throws {
        try await withHost(TestHost()) { host in
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.offline = 2 }
            host.chooser.set { $0.place = "acme/tools" }
            let id = try fire(host, try await host.add(trigger()), ticket())
            try await host.wait(id, .finished)
            #expect(host.repositories.behaviour.cloned == ["acme/tools"])
        }
    }

    /// Wherever the projects are.
    @Test func aCloneInAUsualFolderIsFound() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/corner-shop", "sam/corner-shop")
            _ = try await host.client.perform(.addProject(path: try host.checkout("home/work/website", "acme/website")))
            host.repositories.set { $0.reachable = [Repository(name: "sam/corner-shop")] }
            let id = try fire(host, try await host.add(trigger()), ticket(repo: "sam/corner-shop"))
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == shop && host.repositories.behaviour.cloned.isEmpty)
        }
    }

    @Test func theSameNameOnAnotherServerIsAnotherRepository() async throws {
        try await withHost(TestHost()) { host in
            let elsewhere = try host.checkout("home/dev/corner-shop", "git.acme.example/acme/shop")
            host.repositories.set { $0.reachable = [Repository(name: "acme/shop")] }
            let trigger = try await host.add(trigger())
            func event(_ host: String) -> TriggerEvent { .init(id: host, title: "Fix the cart", url: URL(string: "https://\(host)/acme/shop/pull/3"), fields: ["key": "shop#3", "repo": "acme/shop"], summary: "Pull request") }
            let there = try fire(host, trigger, event("git.acme.example"))
            try await host.wait(there, .finished)
            #expect(host.agent(there).projectPath == elsewhere && host.chooser.behaviour.prompts.isEmpty && host.repositories.behaviour.cloned.isEmpty)
            let id = try fire(host, trigger, event("github.com"))
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath != elsewhere && host.repositories.behaviour.cloned == ["acme/shop"])
        }
        // Its own page is there too, not only what is below it.
        for path in ["", "/", "/pull/3"] {
            let event = TriggerEvent(id: "1", title: "", url: URL(string: "https://git.acme.example/Acme/Shop\(path)"), fields: ["repo": "acme/shop"], summary: "")
            #expect(event.repository == nil && event.repositoryElsewhere == "git.acme.example/acme/shop")
        }
        let longer = TriggerEvent(id: "1", title: "", url: URL(string: "https://acme.example.com/acme/shop-app"), fields: ["repo": "acme/shop"], summary: "")
        #expect(longer.repository == "acme/shop")
    }

    /// Nobody has added it as a project, and GitHub calls it something else than when it was cloned.
    @Test func aCloneThatWasRenamedSinceIsUsed() async throws {
        try await withHost(TestHost()) { host in
            let old = try host.checkout("home/dev/old-tools", "acme/old-tools")
            host.git.set { $0.currentRepositories = [old: "acme/tools"] }
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")] }
            let id = try fire(host, try await host.add(trigger()), ticket(repo: "acme/tools"))
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == old && host.repositories.behaviour.cloned.isEmpty)
        }
    }

    /// What GitHub calls the repository of a folder says nothing about the next one at the same path.
    @Test func aCloneIsNotTakenForWhatWasThereBefore() async throws {
        try await withHost(TestHost()) { host in
            let tools = try host.checkout("home/dev/tools", "acme/tools")
            _ = try await host.client.perform(.addProject(path: tools))
            host.git.set { $0.currentRepositories = [tools: "acme/tools"] }
            host.repositories.set { $0.reachable = ["acme/a", "sam/tools", "acme/tools"].map { Repository(name: $0) } }
            let trigger = try await host.add(trigger())
            try await host.wait(try fire(host, trigger, ticket(1, repo: "acme/a")), .finished)
            try FileManager.default.removeItem(atPath: tools)
            host.repositories.set { $0.clones.removeAll { $0.path == tools } }
            host.git.set { $0.currentRepositories = [tools: "sam/tools"] }
            let sams = try fire(host, trigger, ticket(2, repo: "sam/tools"))
            try await host.wait(sams, .finished)
            #expect(host.agent(sams).projectPath == tools)
            let id = try fire(host, trigger, ticket(3, repo: "acme/tools"))
            try await host.wait(id, .finished)
            #expect(host.repositories.behaviour.cloned == ["acme/a", "sam/tools", "acme/tools"])
        }
    }

    @Test func gitHubIsAskedForNewNamesOnceAndTogether() async throws {
        try await withHost(TestHost()) { host in
            let paths = try (1...25).map { try host.checkout("home/dev/r\($0)", "acme/r\($0)") }
            for path in paths + [try host.checkout("home/dev/other", "gitlab.com/acme/other")] { _ = try await host.client.perform(.addProject(path: path)) }
            host.git.set { $0.currentRepositories = Dictionary(uniqueKeysWithValues: paths.map { ($0, "acme/r") }); $0.currentRepositories[paths[8]] = "acme/new" }
            let trigger = try await host.add(trigger())
            let ids = try (1...3).map { try fire(host, trigger, ticket($0, repo: "Acme/New")) }
            for id in ids { try await host.wait(id, .finished) }
            #expect(ids.allSatisfy { host.agent($0).projectPath == paths[8] })
            #expect(host.git.behaviour.named.sorted() == paths.sorted() && (2...8).contains(host.git.behaviour.mostNaming))
        }
    }

    // MARK: Cloning

    /// One agent looks at what is on this Mac while the clone for another gets done.
    @Test func aCloneThatEndsWhileAnotherAgentLooksIsUsed() async throws {
        try await withHost(TestHost()) { host in
            try host.checkout("home/dev/website", "acme/website")
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.isHeld = true }
            let trigger = try await host.add(trigger()), first = try fire(host, trigger, ticket(1, repo: "acme/tools"))
            try await host.wait("the clone") { host.repositories.behaviour.cloned.count == 1 }
            // What was found before is kept for a moment.
            host.engine.searches.folders.forget()
            let looks = host.repositories.behaviour.searched.count
            host.repositories.set { $0.isLooking = true }
            let second = try fire(host, trigger, ticket(2, repo: "acme/tools"))
            try await host.wait("the look") { host.repositories.behaviour.searched.count > looks }
            host.repositories.set { $0.isHeld = false }
            try await host.wait(first, .finished)
            host.repositories.set { $0.isLooking = false }
            try await host.wait(second, .finished)
            #expect(host.repositories.behaviour.cloned == ["acme/tools"] && host.agent(second).projectPath == host.agent(first).projectPath)
            #expect(try await notes(host, second).isEmpty)
        }
    }

    @Test(arguments: [false, true]) func theReasonOutlivesAFailedClone(byHand: Bool) async throws {
        try await withHost(TestHost()) { host in
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.cloneProblem = "The disk is full." }
            host.chooser.set { $0.place = "acme/tools" }
            let id = try fire(host, try await host.add(trigger()), ticket())
            try await host.wait(id, .waiting)
            if byHand {
                _ = try await host.client.perform(.addProject(path: try host.checkout("elsewhere/tools", "acme/tools")))
            } else {
                host.repositories.set { $0.cloneProblem = nil }
                _ = try await host.client.perform(.stop(id))
                _ = try await host.client.perform(.resume(id))
            }
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectReason == "The ticket is about the cart.")
            guard case .agent(let new) = try await host.client.perform(.startOver(id, in: .folder(host.project))) else { Issue.record("No agent"); return }
            try await host.wait(new, .finished)
        }
    }

    @Test func aRepositoryOfTheUsersIsClonedOnceForAll() async throws {
        try await withHost(TestHost()) { host in
            var settings = host.engine.state.settings
            settings.maxWorkingAgents = 2
            _ = try await host.client.perform(.saveSettings(settings))
            let dev = (try host.checkout("home/dev/website", "acme/website") as NSString).deletingLastPathComponent
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.isHeld = true }
            host.chooser.set { $0.place = "acme/tools"; $0.isHeld = true }
            let trigger = try await host.add(trigger(prompt: "slow"))
            let ids = try (1...10).map { try fire(host, trigger, ticket($0)) }
            try await host.wait("a few to be judged") { host.chooser.behaviour.atOnce == 3 }
            host.chooser.set { $0.isHeld = false }
            try await host.wait("all to need the clone") { ids.allSatisfy { host.agent($0).activity == "Cloning acme/tools" } }
            // Those that are being found or cloned for hold no place.
            let other = try await host.start("slow")
            #expect(host.agent(other).state == .working)
            host.repositories.set { $0.isHeld = false }
            try await host.wait("the first to work") { host.agent(ids[0]).state == .working }
            try await host.wait("the others to be found") { ids.allSatisfy { host.agent($0).projectPath == dev + "/tools" } }
            #expect(host.engine.state.agents.count { $0.state == .working } == 2)
            #expect(ids.dropFirst().allSatisfy { host.agent($0).state == .queued && host.agent($0).activity == "Waiting for another agent to finish" })
            #expect(host.repositories.behaviour.cloned == ["acme/tools"] && host.chooser.behaviour.mostAtOnce == 3)
            #expect(recent(host, .cloned).count == 1 && recent(host, .cloned)[0].hasSuffix("home/dev/tools"))
            #expect(try await notes(host, ids[0]).last?.hasPrefix("Cloned acme/tools into ") == true)
            // Still in the order in which they came up.
            _ = try await host.client.perform(.stop(other))
            try await host.wait("the second") { host.agent(ids[1]).state == .working }
            #expect(host.agent(ids[2]).state == .queued)
            for id in ids.reversed() { _ = try await host.client.perform(.stop(id)) }
            #expect(host.engine.state.projects.map(\.path).sorted() == [dev + "/tools", host.project])
            checkFolders(host)
        }
    }

    @Test func whatIsNotTheUsersIsAskedAboutFirst() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.repositories.set { $0.others = ["acme/tools": RepositoryFacts(name: "acme/tools", about: "", isTheUsers: false)] }
            let trigger = try await host.add(trigger())
            let ids = try (1...3).map { try fire(host, trigger, ticket($0, repo: "acme/tools")) }
            for id in ids { try await host.wait(id, .waiting) }
            #expect(question(host, ids[0])?.why == "acme/tools isn’t on Test Mac, and it isn’t one of yours. Clone it?")
            #expect(question(host, ids[0])?.suggestions == [.init(.repository("acme/tools"), detail: "Clones it into \((host.root.path as NSString).abbreviatingWithTildeInPath), then starts")])
            #expect(host.agent(ids[0]).projectPath == "acme/tools" && host.repositories.behaviour.cloned.isEmpty)
            await #expect(throws: HostError.self) { try await host.reply(ids[0], .allow) }
            try await host.reply(ids[2], .deny(reason: nil))
            #expect(host.agent(ids[2]).state == .stopped && host.agent(ids[2]).activity == "Not started: you said no")

            try await host.reply(ids[0], .start(in: .repository("acme/tools")))
            try await host.wait(ids[0], .finished)
            #expect(host.agent(ids[0]).projectPath == host.root.path + "/tools" && host.agent(ids[0]).projectReason == "You chose it.")
            // Now that it is there, the other one has nothing left to ask.
            try await host.wait(ids[1], .finished)
            #expect(host.repositories.behaviour.cloned == ["acme/tools"] && host.agent(ids[2]).state == .stopped)
        }
    }

    @Test func aProjectAddedByHandHelpsThoseThatWaitForIt() async throws {
        try await withHost(TestHost()) { host in
            host.repositories.set { $0.others = ["acme/tools": RepositoryFacts(name: "acme/tools", about: "", isTheUsers: false)] }
            let open = try await host.add(trigger()), asking = try await host.add(trigger(asksFirst: true))
            let plain = try fire(host, open, ticket(1, repo: "acme/tools")), careful = try fire(host, asking, ticket(2, repo: "acme/tools"))
            for id in [plain, careful] { try await host.wait(id, .waiting) }
            // Not beside a project or where Redcar clones to, so only a person can know of it.
            let tools = try host.checkout("elsewhere/tools", "acme/tools")
            _ = try await host.client.perform(.addProject(path: tools))
            try await host.wait(plain, .finished)
            try await host.wait("the other question") { host.agent(careful).request?.kind == .start(prompt: "say Done") }
            #expect(host.agent(careful).projectPath == tools && host.agent(careful).activity == "Wants to start in tools")
            try await host.reply(careful, .allow)
            try await host.wait(careful, .finished)
            #expect(host.repositories.behaviour.cloned.isEmpty)
        }
    }

    @Test func aCloneThatFailsCanBeTriedAgain() async throws {
        try await withHost(TestHost()) { host in
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.cloneProblem = "The disk is full." }
            let id = try fire(host, try await host.add(trigger(mode: .plan)), ticket(repo: "acme/tools"))
            try await host.wait(id, .waiting)
            #expect(question(host, id)?.why == "Redcar couldn’t clone acme/tools. The disk is full.")
            #expect(question(host, id)?.suggestions == [.init(.repository("acme/tools"), detail: "Try again")])
            #expect(recent(host, .problem) == ["Couldn’t clone acme/tools"])
            host.repositories.set { $0.cloneProblem = nil }
            try await host.reply(id, .start(in: .repository("acme/tools")))
            try await host.wait(id, .finished)
            // Without any project or folder of clones there is only one place for it.
            #expect(host.agent(id).projectPath == host.root.path + "/home/Developer/tools" && host.agent(id).permissionMode == .plan)
        }
    }

    /// The engine and what really asks GitHub and clones, with only `gh` made up.
    @Test func whatAsksGitHubDoesAllThatTheEngineNeeds() async throws {
        let box = try await GitSandbox().makeShop()
        try box.stub("gh", """
        ROOT='\(box.root)'; echo "$1 $2" >> "$ROOT/calls"
        case "$*" in
        # Not online yet.
        *user/repos*) if [ ! -e "$ROOT/awake" ]; then touch "$ROOT/awake"; echo 'dial tcp: no such host' >&2; exit 1; fi
            echo '[{"full_name":"acme/tools","description":"Odds and ends","private":true}]';;
        *graphql*) echo '{"data":{"search":{"nodes":[{"title":"Bump the linter","repository":{"nameWithOwner":"acme/tools"}}]}}}';;
        *repos/acme/tools*) echo '{"full_name":"acme/tools","private":true}';;
        *"clone acme/tools"*) if [ ! -e "$ROOT/allowed" ]; then echo 'git@github.com: Permission denied (publickey).' >&2; exit 1; fi
            git clone -q "$ROOT/origin.git" "$4" && git -C "$4" remote set-url origin https://github.com/acme/tools.git;;
        *) echo 'gh: Not Found (HTTP 404)' >&2; exit 1;;
        esac
        """)
        try await withHost(TestHost(realGit: box, realRepositories: GitHubRepositories(environment: box.environment, home: box.root))) { host in
            host.chooser.set { $0.place = "acme/tools" }
            let trigger = try await host.add(trigger())
            let first = try fire(host, trigger, ticket())
            try await host.wait(first, .waiting)
            #expect(question(host, first)?.why == "Redcar couldn’t clone acme/tools. The reason given: git@github.com: Permission denied (publickey).")
            #expect(host.chooser.behaviour.prompts.first?.contains("1: acme/tools – Odds and ends [pull requests that mention SHOP-148: 1]\n    the user’s latest pull requests there: Bump the linter\n") == true)
            try box.write("", to: "allowed", in: box.root)
            try await host.reply(first, .start(in: .repository("acme/tools")))
            try await host.wait(first, .finished)
            let tools = host.root.path.realPath + "/home/Developer/tools"
            #expect(host.agent(first).projectPath == tools && box.read("list.txt", in: tools) == "one\ntwo\nthree\n")

            // Now it is there, by whatever name it is asked for.
            let second = try fire(host, trigger, ticket(149, repo: "acme/Tools"))
            try await host.wait(second, .finished)
            let missing = try fire(host, trigger, ticket(150, repo: "acme/gone"))
            try await host.wait(missing, .waiting)
            #expect(host.agent(second).projectPath == tools && host.engine.state.projects.map(\.path) == [tools])
            #expect(question(host, missing)?.why == "Redcar can’t clone acme/gone. There is no repository acme/gone on GitHub, or your account can’t see it.")
            #expect(box.read("calls", in: box.root)?.split(separator: "\n").count { $0 == "repo clone" } == 2)
        }
    }

    @Test func whatWasClonedByHandMeanwhileIsUsed() async throws {
        let before = try TestHost()
        try before.checkout("home/dev/website", "acme/website")
        let id = try fire(before, try await before.add(trigger()), ticket(repo: "acme/gone"))
        try await before.wait(id, .waiting)
        await before.engine.shutdown()
        try await withHost(TestHost(starting: false, reusing: before)) { host in
            let gone = try host.checkout("home/dev/gone", "acme/gone")
            host.engine.start()
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == gone && host.repositories.behaviour.cloned.isEmpty)
        }
    }

    @Test func whereClonesGoCanBeChosen() async throws {
        try await withHost(TestHost()) { host in
            @MainActor func set(_ folder: String?) async throws {
                var settings = host.engine.state.settings
                settings.cloneFolder = folder
                _ = try await host.client.perform(.saveSettings(settings))
            }
            #expect(try await host.engine.cloneFolder() == host.root.path + "/home/Developer")
            // One of the usual folders counts only with a repository in it.
            try FileManager.default.createDirectory(atPath: host.root.path + "/home/dev/notes", withIntermediateDirectories: true)
            try host.checkout("home/src/a", "sam/a")
            #expect(try await host.engine.cloneFolder() == host.root.path + "/home/src")
            for path in ["work/a", "work/b", "home/mine", "home/yours", "home/theirs"] { _ = try await host.client.perform(.addProject(path: try host.checkout(path))) }
            // Most projects are in the home folder, which isn't for clones.
            #expect(try await host.engine.cloneFolder() == host.root.path + "/work")
            try await set(host.project + "/")
            #expect(try await host.engine.cloneFolder() == host.project)
            try await set("/no/such/folder")
            await #expect(throws: HostError.self) { _ = try await host.engine.cloneFolder() }
            try await set(" ")
            #expect(host.engine.state.settings.cloneFolder == nil)
            // Looking through the home folder would have macOS ask about much of what is in it.
            _ = await host.engine.checkouts()
            #expect(host.repositories.behaviour.searched.flatMap(\.self).allSatisfy { $0 != host.engine.home })
        }
    }

    @Test func aRepositoryIsFoundUnderItsNewName() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            let tools = try host.checkout("tools", "acme/tools")
            host.repositories.set { $0.others = ["acme/old-tools": RepositoryFacts(name: "acme/tools", about: "", isTheUsers: false)] }
            let id = try fire(host, try await host.add(trigger()), ticket(repo: "acme/old-tools"))
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == tools && host.repositories.behaviour.cloned.isEmpty)
        }
    }

    // MARK: By hand

    @Test func aPersonCanStartAnAgentInARepository() async throws {
        try await withHost(TestHost()) { host in
            host.repositories.set { $0.others = ["acme/tools": RepositoryFacts(name: "acme/tools", about: "", isTheUsers: false)] }
            func start(_ place: String) async throws -> Agent.ID {
                guard case .agent(let id) = try await host.client.perform(.startAgent(title: nil, AgentPlan(prompt: "say Hello", projectPath: place, usesWorktree: false), images: [Data("x".utf8)])) else { throw HostError("No agent") }
                return id
            }
            for place in ["", "tools", "acme/..", "/no/such/folder"] { await #expect(throws: HostError.self) { _ = try await start(place) } }
            // They named it, so there is nothing to ask.
            let id = try await start("acme/tools")
            try await host.wait(id, .finished)
            #expect(host.repositories.behaviour.cloned == ["acme/tools"] && host.agent(id).projectReason == nil)
            #expect(try await notes(host, id).count == 1)
            let typo = try await start("acme/tols")
            try await host.wait(typo, .waiting)
            #expect(question(host, typo)?.why == "Redcar can’t clone acme/tols. GitHub has no acme/tols, or your account can’t see it.")
            // Nothing to learn from what no trigger did.
            #expect(host.engine.choices.isEmpty)
        }
    }

    @Test func whatIsOnThisMacIsOfferedAsAFolder() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.git.set { $0.repositories = [host.project: ["sam/shop", "acme/shop"]] }
            let tools = try host.checkout("tools", "acme/tools"), notes = try host.checkout("home/dev/notes")
            host.repositories.set { $0.reachable = ["acme/new", "Acme/Shop", "acme/tools", "sam/shop"].map { Repository(name: $0) } }
            #expect(try await host.client.perform(.loadRepositories) == .repositories([Repository(name: "acme/new")]))
            host.repositories.set { $0.offline = 1 }
            #expect(try await host.client.perform(.loadFolders) == .folders([tools, notes]))
            await #expect(throws: HostError("Couldn’t reach GitHub.")) { _ = try await host.client.perform(.loadRepositories) }
        }
    }

    // MARK: Asking first

    @Test func anAgentThatAsksFirstNamesItsProject() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop")
            let website = try host.checkout("home/dev/website", "acme/website")
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")] }
            host.chooser.set { $0.place = "shop" }
            let trigger = try await host.add(trigger(asksFirst: true))
            let first = try fire(host, trigger, ticket(1)), second = try fire(host, trigger, ticket(2))
            for id in [first, second] { try await host.wait(id, .waiting) }
            #expect(host.agent(first).request?.kind == .start(prompt: "say Done") && host.agent(first).activity == "Wants to start in shop")
            #expect(host.agent(first).projectPath == shop && host.agent(first).projectReason != nil && host.launches.isEmpty)
            try await host.reply(first, .allow)
            try await host.wait(first, .finished)
            // Yes, but over there.
            try await host.reply(second, .start(in: .folder(website)))
            try await host.wait(second, .finished)
            #expect(host.agent(second).projectPath == website && host.agent(second).projectReason == "You chose it.")
            #expect(host.engine.choices.map(\.insteadOf) == [shop] && host.engine.choices.map(\.place) == [website])

            // Cloning waits for the yes too.
            host.chooser.set { $0.place = "acme/tools" }
            let third = try fire(host, trigger, ticket(3))
            try await host.wait(third, .waiting)
            #expect(host.agent(third).activity == "Wants to start in acme/tools" && host.repositories.behaviour.cloned.isEmpty)
            try await host.reply(third, .allow)
            try await host.wait(third, .finished)
            #expect(host.repositories.behaviour.cloned == ["acme/tools"] && host.agent(third).projectReason != nil)
            // The answer to where is a yes as well.
            host.chooser.set { $0.place = nil }
            let fourth = try fire(host, trigger, ticket(4))
            try await host.wait("the question") { question(host, fourth) != nil }
            try await host.reply(fourth, .start(in: .folder(shop)))
            try await host.wait(fourth, .finished)
            // And so is anything a person says to one that was stopped.
            let fifth = try fire(host, trigger, ticket(5))
            try await host.wait("the question") { question(host, fifth) != nil }
            _ = try await host.client.perform(.stop(fifth))
            host.chooser.set { $0.place = "shop" }
            try await host.say(fifth, "say More")
            try await host.wait("both") { host.agent(fifth).outcome == "More" }
        }
    }

    @Test func onlyTheFirstOfTwoAnswersCounts() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop"), website = try host.checkout("home/dev/website", "acme/website")
            let id = try fire(host, try await host.add(trigger()), ticket())
            try await host.wait(id, .waiting)
            let request = host.agent(id).request?.id, phone = host.engine.client(deviceName: "Sam’s iPhone")
            _ = try await phone.perform(.reply(id, .start(in: .folder(shop)), requestID: request))
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.reply(id, .start(in: .folder(website)), requestID: request)) }
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == shop && host.launches.count == 1)
            #expect(recent(host, .answered) == ["Sam’s iPhone chose shop for SHOP-148 Fix the cart"])
        }
    }

    // MARK: In the middle of it

    @Test func findingCanBeStoppedAndGoesOnLater() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop")
            try host.checkout("home/dev/website", "acme/website")
            host.chooser.set { $0.place = "website"; $0.isHeld = true; $0.isDeaf = true }
            let trigger = try await host.add(trigger())
            let id = try fire(host, trigger, ticket()), gone = try fire(host, trigger, ticket(2))
            try await host.wait("Claude to be asked") { host.chooser.behaviour.atOnce == 2 }
            _ = try await host.client.perform(.retitle(id, "The cart"))
            _ = try await host.client.perform(.stop(id))
            _ = try await host.client.perform(.remove(gone, deletingWorktree: true))
            #expect(host.agent(id).activity == "Stopped by you before it started")
            // What it is sent now is kept, and has it go on. The first answer comes too late.
            host.chooser.set { $0.place = "shop" }
            try await host.say(id, "say And this")
            #expect(host.agent(id).state == .queued && host.agent(id).activity == "Finding its project" && host.agent(id).queuedMessages == ["say And this"])
            try await host.wait("Claude to be asked again") { host.chooser.behaviour.atOnce == 3 }
            host.chooser.set { $0.isHeld = false }
            try await host.wait("both") { host.agent(id).outcome == "And this" }
            #expect(host.said == ["say Done", "say And this"] && host.agent(id).projectPath == shop && host.agent(id).title == "The cart")
            #expect(host.engine.state.agents.count == 1 && host.engine.searches.running.isEmpty)
            checkFolders(host)
        }
    }

    @Test func aCloneNobodyNeedsAnyMoreEnds() async throws {
        try await withHost(TestHost()) { host in
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.isHeld = true }
            let trigger = try await host.add(trigger())
            let ids = try (1...2).map { try fire(host, trigger, ticket($0, repo: "acme/tools")) }
            try await host.wait("the clone") { host.repositories.behaviour.cloned.count == 1 && ids.allSatisfy { host.agent($0).activity == "Cloning acme/tools" } }
            _ = try await host.client.perform(.stop(ids[0]))
            try await Task.sleep(for: .milliseconds(50))
            #expect(host.repositories.behaviour.cancelled == 0)
            _ = try await host.client.perform(.interrupt(ids[1]))
            #expect(host.agent(ids[1]).state == .stopped)
            // At once, while the first is still cleaning up.
            _ = try await host.client.perform(.resume(ids[0]))
            try await host.wait("the second clone") { host.repositories.behaviour.cloned.count == 2 }
            host.repositories.set { $0.isHeld = false }
            try await host.wait(ids[0], .finished)
            #expect(host.repositories.behaviour.cancelled == 1 && host.repositories.behaviour.cloned.count == 2)
            #expect(recent(host, .problem).isEmpty && host.agent(ids[1]).state == .stopped && host.engine.searches.clones.isEmpty)
        }
    }

    @Test(arguments: [false, true]) func quittingInTheMiddleLosesNothing(whileCloning: Bool) async throws {
        let before = try TestHost()
        before.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.isHeld = true }
        before.chooser.set { $0.place = "acme/tools"; $0.isHeld = !whileCloning }
        let trigger = try await before.add(trigger())
        let id = try fire(before, trigger, ticket())
        try await before.wait("the middle") { whileCloning ? before.repositories.behaviour.cloned.count == 1 : before.chooser.behaviour.atOnce == 1 }
        let began = ContinuousClock.now
        await before.engine.shutdown()
        #expect(ContinuousClock.now - began < .seconds(10) && before.repositories.behaviour.cancelled == (whileCloning ? 1 : 0))
        // The trigger is no longer needed for what it began.
        let paused = try TestHost(starting: false, reusing: before)
        _ = try await paused.client.perform(.deleteTrigger(trigger.id))
        #expect(paused.agent(id).state == .queued && paused.agent(id).projectPath == (whileCloning ? "acme/tools" : ""))
        await paused.engine.shutdown()
        try await withHost(TestHost(starting: false, reusing: before)) { host in
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")] }
            host.chooser.set { $0.place = "acme/tools" }
            host.engine.start()
            try await host.wait(id, .finished)
            #expect(host.said == ["say Done"] && host.agent(id).projectReason == "The ticket is about the cart.")
            #expect(host.chooser.behaviour.prompts.count == (whileCloning ? 0 : 1))
            #expect(try await notes(host, id).count == 2)
        }
    }

    @Test func aQuestionAboutThePlaceSurvivesARestart() async throws {
        let before = try TestHost()
        let id = try fire(before, try await before.add(trigger()), ticket())
        try await before.wait(id, .waiting)
        let request = before.agent(id).request
        try await withHost(before.restarted()) { host in
            #expect(host.agent(id).request == request && request != nil)
            _ = try await host.client.perform(.stop(id))
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .waiting)
            try await host.reply(id, .start(in: .folder(host.project)))
            try await host.wait(id, .finished)
        }
    }

    @Test func whatChangesWhileClaudeChoosesDoesNoHarm() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.chooser.set { $0.place = "shop"; $0.isHeld = true }
            var trigger = try await host.add(trigger())
            let id = try fire(host, trigger, ticket())
            try await host.wait("Claude to be asked") { host.chooser.behaviour.atOnce == 1 }
            trigger.then = .notify(text: "x")
            try await host.add(trigger)
            _ = try await host.client.perform(.removeProject(path: host.project))
            try FileManager.default.removeItem(atPath: host.project)
            host.chooser.set { $0.isHeld = false }
            try await host.wait(id, .waiting)
            #expect(question(host, id)?.why.hasPrefix("There is no folder at ") == true && host.agent(id).projectReason == nil)
        }
    }

    // MARK: Starting over

    @Test func anAgentInTheWrongProjectIsStartedOver() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop"), website = try host.checkout("home/dev/website", "acme/website")
            host.chooser.set { $0.place = "shop" }
            let trigger = try await host.add(trigger(prompt: "slow", mode: .plan))
            let id = try fire(host, trigger, ticket())
            try await host.wait("the work") { host.agent(id).activity == "Running the tests" }
            for place in [Place.folder(shop), .repository("Acme/Shop")] { await #expect(throws: HostError.self) { _ = try await host.client.perform(.startOver(id, in: place)) } }
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.startOver(id, in: .folder("/no/such/folder"))) }
            guard case .agent(let new) = try await host.client.perform(.startOver(id, in: .folder(website))) else { Issue.record("No agent"); return }
            try await host.wait(id, .stopped)
            try await host.wait("the work there") { host.agent(new).activity == "Running the tests" }
            let old = host.agent(id), agent = host.agent(new)
            #expect(agent.projectPath == website && agent.projectReason == "You chose it." && agent.title == old.title && agent.reason == old.reason && agent.permissionMode == .plan)
            #expect(host.said == ["slow", "slow"] && old.projectPath == shop)
            #expect(host.engine.choices.map(\.insteadOf) == [shop] && host.engine.choices.map(\.key) == ["SHOP-148"])
            // Once is enough.
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.startOver(id, in: .folder(host.project))) }
            _ = try await host.client.perform(.stop(new))
            try await host.wait(new, .stopped)

            host.chooser.set { $0.place = "website" }
            let next = try fire(host, trigger, ticket(149))
            try await host.wait("the next") { host.agent(next).state == .working }
            #expect(host.chooser.behaviour.prompts.last?.contains("- SHOP-148 Fix the cart (same trigger): 1, corrected from 2") == true)
            _ = try await host.client.perform(.stop(next))
        }
    }

    @Test func aWrongAnswerCanBeTakenBack() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop"), website = try host.checkout("home/dev/website", "acme/website"), tools = try host.checkout("home/dev/tools", "acme/tools")
            let trigger = try await host.add(trigger()), other = try fire(host, trigger, ticket(1)), id = try fire(host, trigger, ticket())
            for (id, place) in [(other, shop), (id, shop)] {
                try await host.wait(id, .waiting)
                try await host.reply(id, .start(in: .folder(place)))
                try await host.wait(id, .finished)
            }
            guard case .agent(let second) = try await host.client.perform(.startOver(id, in: .folder(website))) else { Issue.record("No agent"); return }
            try await host.wait(second, .finished)
            #expect(host.engine.choices.map(\.key) == ["SHOP-148", "SHOP-1"])
            // From the wrong row to the next.
            guard case .agent(let third) = try await host.client.perform(.startOver(second, in: .folder(tools))) else { Issue.record("No agent"); return }
            try await host.wait(third, .finished)
            #expect(host.engine.choices.map(\.place) == [tools, shop] && host.engine.choices.map(\.insteadOf) == [shop, nil])
        }
    }

    /// A script may give everything the same title and no key.
    @Test func takingOneAnswerBackLeavesTheOthers() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop"), website = try host.checkout("home/dev/website", "acme/website")
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")] }
            let trigger = try await host.add(trigger())
            func event(_ id: String) -> TriggerEvent { .init(id: id, title: "Build failed", fields: ["details": id], summary: "Build failed") }
            let first = try fire(host, trigger, event("1"))
            try await host.wait(first, .waiting)
            try await host.reply(first, .start(in: .folder(shop)))
            try await host.wait(first, .finished)
            host.chooser.set { $0.place = "shop" }
            let second = try fire(host, trigger, event("2"))
            try await host.wait(second, .finished)
            // A repository, which is a folder by the time that this is taken back too.
            guard case .agent(let third) = try await host.client.perform(.startOver(second, in: .repository("acme/tools"))) else { Issue.record("No agent"); return }
            try await host.wait(third, .finished)
            #expect(host.engine.choices.map(\.place) == ["acme/tools", shop] && host.engine.choices.map(\.insteadOf) == [shop, nil])
            guard case .agent(let fourth) = try await host.client.perform(.startOver(third, in: .folder(website))) else { Issue.record("No agent"); return }
            try await host.wait(fourth, .finished)
            #expect(host.engine.choices.map(\.place) == [website, shop] && host.engine.choices.map(\.insteadOf) == [shop, nil])
        }
    }

    @Test func anAgentThatWasStartedOverStaysStoppedAfterALimit() async throws {
        let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        try await withHost(TestHost(now: { date.withLock { $0 } })) { host in
            var settings = host.engine.state.settings
            settings.resumesAfterLimit = true
            _ = try await host.client.perform(.saveSettings(settings))
            try host.checkout("home/dev/shop", "acme/shop")
            let website = try host.checkout("home/dev/website", "acme/website")
            host.chooser.set { $0.place = "shop" }
            let id = try fire(host, try await host.add(trigger(prompt: "limit 1800003600")), ticket())
            try await host.wait(id, .stopped)
            #expect(host.agent(id).limitedUntil != nil)
            guard case .agent(let new) = try await host.client.perform(.startOver(id, in: .folder(website))) else { Issue.record("No agent"); return }
            try await host.wait(new, .stopped)
            date.withLock { $0 += 7200 }
            host.engine.resumeAfterLimits()
            #expect(host.agent(id).state == .stopped && host.agent(new).state != .stopped)
        }
    }

    @Test func startingOverKeepsWhatLedToIt() async throws {
        try await withHost(TestHost()) { host in
            let shop = try host.checkout("home/dev/shop", "acme/shop")
            host.chooser.set { $0.place = "acme/tools" }
            host.repositories.set { $0.reachable = [Repository(name: "acme/tools")]; $0.isHeld = true }
            let id = try fire(host, try await host.add(trigger()), ticket())
            try await host.wait("the clone") { host.repositories.behaviour.cloned.count == 1 }
            // Even before it has begun.
            guard case .agent(let new) = try await host.client.perform(.startOver(id, in: .folder(shop))) else { Issue.record("No agent"); return }
            try await host.wait(new, .finished)
            #expect(host.agent(id).state == .stopped)
            try await host.wait("the clone to end") { host.repositories.behaviour.cancelled == 1 }
            #expect(try host.session(new).work.lineage == host.session(id).work.lineage)
        }
    }

    // MARK: Previews

    @Test func aPreviewSaysWhereEachWouldBeWorkedOn() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.git.set { $0.repositories = [host.project: ["acme/shop"]] }
            let website = try host.checkout("website", "acme/website")
            host.repositories.set {
                $0.reachable = [Repository(name: "acme/mine")]
                $0.others = ["other/tools": RepositoryFacts(name: "other/tools", about: "", isTheUsers: false), "acme/old": RepositoryFacts(name: "acme/website", about: "", isTheUsers: true)]
            }
            let names = ["acme/shop", "Acme/Website", "acme/mine", "other/tools", "acme/old", "other/tools"]
            host.watcher.shown = TriggerPreview(matches: names.enumerated().map { .init(id: "\($0.offset)", title: $0.element, url: URL(string: "https://github.com/\($0.element)/pull/1")) }
                + [.init(id: "SHOP-1", title: "x", url: URL(string: "https://acme.example.com/browse/SHOP-1")), .init(id: "s", title: "x", place: .repository("acme/shop"))])
            func preview(_ trigger: Trigger) async throws -> [TriggerPreview.Match] {
                guard case .preview(let preview) = try await host.client.perform(.previewTrigger(trigger)) else { throw HostError("No preview") }
                return preview.matches
            }
            let matches = try await preview(trigger(when: .github(query: "x")))
            #expect(matches.map(\.place) == [.folder(host.project), .folder(website), .repository("acme/mine"), .repository("other/tools"), .folder(website), .repository("other/tools"), nil, .folder(host.project)])
            let note = "Redcar would ask before cloning other/tools"
            #expect(matches.map(\.note) == [nil, nil, nil, note, nil, note, nil, nil])
            #expect(host.repositories.behaviour.asked.sorted() == ["acme/mine", "acme/old", "other/tools"])
            // A place that is given is the place for all, and needs no permission.
            #expect(try await preview(trigger(host.project)).allSatisfy { $0.place == .folder(host.project) && $0.note == nil })
            #expect(try await preview(trigger("other/tools")).allSatisfy { $0.place == .repository("other/tools") && $0.note == nil })
            #expect(host.repositories.behaviour.cloned.isEmpty && host.chooser.behaviour.prompts.isEmpty)
        }
    }
}
#endif
