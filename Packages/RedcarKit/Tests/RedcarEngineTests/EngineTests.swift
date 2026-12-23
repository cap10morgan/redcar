#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@MainActor
@Suite struct EngineTests {
    private func kinds(_ host: TestHost) -> [Activity.Kind] { host.engine.state.recent.map(\.kind).reversed() }

    private func ticketTrigger(_ host: TestHost, prompt: String = "say {{title}}", asksFirst: Bool = false) -> Trigger {
        Trigger(name: "Implement tickets", isOn: true, when: .jira(query: "x"), then: .startAgent(AgentPlan(prompt: prompt, projectPath: host.project, asksFirst: asksFirst)))
    }

    private func ticket(_ key: String = "SHOP-1") -> TriggerEvent {
        TriggerEvent(id: key, title: "Fix the cart", url: URL(string: "https://example.com/1"), fields: ["key": key], summary: "\(key) moved to In Progress")
    }

    // MARK: Starting

    @Test func onlySoManyWorkAtOnceAndWaitingHoldsNoPlace() async throws {
        try await withHost(TestHost()) { host in
            var settings = host.engine.state.settings
            settings.maxWorkingAgents = 1
            _ = try await host.client.perform(.saveSettings(settings))
            let first = try await host.start("slow")
            let second = try await host.start("ask")
            let third = try await host.start("say Third")
            #expect(host.agent(first).state == .working)
            #expect(host.agent(second).state == .queued && host.agent(third).state == .queued)
            try await host.wait("the first to get going") { host.agent(first).activity == "Running the tests" }
            _ = try await host.client.perform(.stop(first))
            // The second one gets the place, asks, and so makes room for the third.
            try await host.wait(second, .waiting)
            try await host.wait(third, .finished)
            #expect(host.launches.count == 3)
        }
    }

    @Test func aQueuedAgentCanBeStoppedAndStartedLater() async throws {
        try await withHost(TestHost()) { host in
            var settings = host.engine.state.settings
            settings.maxWorkingAgents = 1
            _ = try await host.client.perform(.saveSettings(settings))
            let busy = try await host.start("slow")
            let queued = try await host.start("say Hello")
            _ = try await host.client.perform(.stop(queued))
            #expect(host.agent(queued).state == .stopped)
            #expect(host.agent(queued).activity == "Stopped by you before it started")
            _ = try await host.client.perform(.resume(queued))
            #expect(host.agent(queued).state == .queued)
            _ = try await host.client.perform(.stop(busy))
            try await host.wait(queued, .finished)
            #expect(host.said.contains("say Hello"))
        }
    }

    @Test func aTriggerStartsAnAgentInItsOwnWorktree() async throws {
        try await withHost(TestHost()) { host in
            let trigger = try await host.add(ticketTrigger(host))
            #expect(host.watcher.watched == [trigger])
            host.git.set { $0.delay = .milliseconds(100) }
            host.watcher.onFire?(trigger, ticket())
            let id = try #require(host.engine.state.agents.first?.id)
            #expect(host.agent(id).activity == "Preparing a worktree")
            try await host.wait(id, .finished)
            let agent = host.agent(id)
            #expect(agent.title == "SHOP-1 Fix the cart")
            #expect(agent.reason == .trigger(id: trigger.id, name: "Implement tickets", event: "SHOP-1 moved to In Progress", url: URL(string: "https://example.com/1")))
            #expect(agent.workingPath == host.project + "-shop-1" && agent.branch == "redcar/shop-1")
            #expect(agent.outcome == "Fix the cart")
            #expect(host.engine.state.triggers.first?.lastFired != nil)
            #expect(kinds(host) == [.fired, .finished])
            #expect(host.engine.state.recent.last?.agentID == id)
            try await host.wait("the changes") { host.agent(id).changes != nil }
        }
    }

    @Test func aTriggerThatWasTurnedOffDoesNothing() async throws {
        try await withHost(TestHost()) { host in
            var trigger = try await host.add(ticketTrigger(host))
            trigger.isOn = false
            try await host.add(trigger)
            #expect(host.watcher.watched.allSatisfy { !$0.isOn })
            host.watcher.onFire?(trigger, ticket())
            #expect(host.engine.state.agents.isEmpty)
        }
    }

    @Test func askingFirstWaitsForAYes() async throws {
        try await withHost(TestHost()) { host in
            let trigger = try await host.add(ticketTrigger(host, asksFirst: true))
            host.watcher.onFire?(trigger, ticket("SHOP-1"))
            host.watcher.onFire?(trigger, ticket("SHOP-2"))
            let ids = host.engine.state.agents.map(\.id)
            try #require(ids.count == 2)
            #expect(host.agent(ids[0]).request?.kind == .start(prompt: "say Fix the cart"))
            #expect(host.git.behaviour.made.isEmpty && host.launches.isEmpty)
            await #expect(throws: HostError.self) { try await host.say(ids[0], "go") }
            await #expect(throws: HostError.self) { try await host.reply(ids[0], .text("go")) }
            try await host.reply(ids[0], .allow)
            try await host.wait(ids[0], .finished)
            try await host.reply(ids[1], .deny(reason: nil))
            #expect(host.agent(ids[1]).state == .stopped)
            #expect(host.launches.count == 1)
        }
    }

    @Test func aFailedWorktreeSaysWhyAndCanBeTriedAgain() async throws {
        try await withHost(TestHost()) { host in
            host.git.set { $0.worktreeProblem = "The disk is full." }
            let id = try await host.start("say Hello", worktree: true)
            try await host.wait(id, .failed)
            #expect(host.agent(id).outcome == "The disk is full.")
            #expect(host.launches.isEmpty)
            host.git.set { $0.worktreeProblem = nil }
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .finished)
            #expect(host.agent(id).branch == "redcar/say-hello")
        }
    }

    @Test func stoppingWhileTheWorktreeIsMadeKeepsTrackOfIt() async throws {
        try await withHost(TestHost()) { host in
            host.git.set { $0.delay = .milliseconds(150) }
            let id = try await host.start("say Hello", worktree: true)
            try await host.wait("git to begin") { host.git.behaviour.asked == 1 }
            _ = try await host.client.perform(.stop(id))
            #expect(host.agent(id).state == .stopped)
            try await host.wait("the worktree") { host.agent(id).branch != nil }
            #expect(host.agent(id).state == .stopped && host.launches.isEmpty)
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .finished)
            #expect(host.git.behaviour.made.count == 1)
        }
    }

    @Test func startingByHandChecksWhatItIsGiven() async throws {
        try await withHost(TestHost()) { host in
            for plan in [AgentPlan(prompt: "x", projectPath: "/no/such/folder"), AgentPlan(prompt: "x", projectPath: ""), AgentPlan(prompt: "  ", projectPath: host.project)] {
                await #expect(throws: HostError.self) { _ = try await host.client.perform(.startAgent(title: nil, plan)) }
            }
            #expect(host.engine.state.agents.isEmpty)
            host.git.set { $0.isRepository = false }
            let id = try await host.start("say Hello", worktree: true)
            try await host.wait(id, .finished)
            #expect(host.agent(id).workingPath == host.project && host.agent(id).branch == nil)
            #expect(host.engine.state.projects.map(\.path) == [host.project])
        }
    }

    // MARK: Standing answers

    @Test func aStandingAnswerRepliesAndSaysSo() async throws {
        try await withHost(TestHost()) { host in
            let trigger = try await host.add(Trigger(name: "Always blue", isOn: true, when: asking("colours"), then: .reply(text: "Blue")))
            let id = try await host.start("ask Which color?")
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "You chose Blue")
            // Whoever judges it must see what there is to choose from.
            #expect(host.watcher.asked.first?.text == "Which color?\n- Red: warm\n- Blue: cool")
            let answer = try await host.transcript(id).compactMap { if case .user(let text, let by?, _) = $0.kind { "\(by): \(text)" } else { nil } }
            #expect(answer == ["Always blue: Blue"])
            let entry = try #require(host.engine.state.recent.first { $0.kind == .answeredAutomatically })
            #expect(entry.triggerID == trigger.id && entry.agentID == id)
            #expect(host.engine.state.triggers.first?.lastFired != nil)
        }
    }

    @Test func aStandingAnswerIsMatchedWithAllThatWasSaid() async throws {
        try await withHost(TestHost()) { host in
            host.watcher.answers = false
            try await host.add(Trigger(name: "Run it", isOn: true, when: asking(example: "Should I run this?"), then: .reply(text: "Yes")))
            let message = "This removes everything.\n\nShould I run this?\n\n```\ndropdb production\n```"
            let id = try await host.start("say \(message)")
            try await host.wait(id, .waiting)
            try await host.wait("the check") { !host.watcher.asked.isEmpty }
            #expect(host.watcher.asked.first?.text == message)
            #expect(host.agent(id).request?.kind == .message("Should I run this?\n\n```\ndropdb production\n```"))
        }
    }

    @Test func aPersonWhoAnswersFirstWins() async throws {
        try await withHost(TestHost()) { host in
            host.watcher.delay = .milliseconds(200)
            try await host.add(Trigger(name: "Always blue", isOn: true, when: asking("colours"), then: .reply(text: "Blue")))
            let id = try await host.start("ask Which color?")
            try await host.wait(id, .waiting)
            try await host.wait("the match to begin") { !host.watcher.asked.isEmpty }
            try await host.reply(id, .answers(["Which color?": ["Red"]]))
            try await host.wait(id, .finished)
            try await Task.sleep(for: .milliseconds(300))
            #expect(host.decisions.count == 1)
            #expect(host.agent(id).outcome == "You chose Red")
            #expect(!kinds(host).contains(.answeredAutomatically))
        }
    }

    @Test func noMoreThanThreeAutomaticAnswersInARow() async throws {
        try await withHost(TestHost()) { host in
            for name in 1...4 { try await host.add(Trigger(name: "Again \(name)", isOn: true, when: asking("anything"), then: .reply(text: "then ask Again?"))) }
            let id = try await host.start("ask Again?")
            try await host.wait("the limit") { host.agent(id).state == .waiting && host.decisions.count == 3 && host.agent(id).request?.summary == "Again?" }
            try await Task.sleep(for: .milliseconds(200))
            #expect(host.decisions.count == 3)
            #expect(try await host.transcript(id).contains { if case .note(let text) = $0.kind { text.contains("3 times in a row") } else { false } })
            // A person's answer starts the count again.
            try await host.reply(id, .text("then ask Again?"))
            try await host.wait("three more") { host.decisions.count == 7 && host.agent(id).state == .waiting }
            #expect(kinds(host).count { $0 == .answeredAutomatically } == 6)
        }
    }

    @Test func permissionsPlansAndStartsAlwaysGoToAPerson() async throws {
        try await withHost(TestHost()) { host in
            try await host.add(Trigger(name: "Yes to all", isOn: true, when: asking(), then: .reply(text: "Yes")))
            let permission = try await host.start("permit rm -rf x")
            let plan = try await host.start("plan Do it")
            let start = try await host.start("say x", asksFirst: true)
            try await host.wait(permission, .waiting)
            try await host.wait(plan, .waiting)
            try await Task.sleep(for: .milliseconds(200))
            #expect(host.watcher.asked.isEmpty && host.decisions.isEmpty)
            #expect([permission, plan, start].allSatisfy { host.agent($0).state == .waiting })
            // Not even if something went wrong further up.
            let request = host.agent(permission).request?.id
            #expect(throws: HostError.self) { try host.session(permission).reply(.text("Yes"), requestID: request, from: .trigger(id: UUID(), name: "Yes to all")) }
            #expect(throws: HostError.self) { try host.session(permission).reply(.allow, requestID: request, from: .trigger(id: UUID(), name: "Yes to all")) }
        }
    }

    @Test func onlyTriggersThatApplyAreConsidered() async throws {
        try await withHost(TestHost()) { host in
            let source = try await host.add(ticketTrigger(host, prompt: "ask Which color?"))
            let mine = try await host.add(Trigger(name: "Mine", isOn: true, when: asking("x", from: source.id), then: .reply(text: "Blue")))
            try await host.add(Trigger(name: "Another's", isOn: true, when: asking("x", from: UUID()), then: .reply(text: "No")))
            try await host.add(Trigger(name: "Off", isOn: false, when: asking("x"), then: .reply(text: "No")))
            try await host.add(Trigger(name: "Failures", isOn: true, when: .agent(.init(moment: .fails)), then: .reply(text: "No")))
            host.watcher.onFire?(source, ticket())
            try await host.wait("the answer") { host.decisions.count == 1 }
            #expect(host.watcher.asked.first?.among == [mine])
        }
    }

    @Test func agentTriggersStartAgentsOnceAndDoNotLoop() async throws {
        try await withHost(TestHost()) { host in
            let a = try await host.add(Trigger(name: "Check it", isOn: true, when: .agent(.init(moment: .finishes)), then: .startAgent(AgentPlan(prompt: "say Checked {{title}}", projectPath: host.project, usesWorktree: false))))
            let first = try await host.start("say Hello")
            try await host.wait("the second agent") { host.engine.state.agents.count == 2 && host.engine.state.agents.allSatisfy { $0.state == .finished } }
            try await Task.sleep(for: .milliseconds(200))
            #expect(host.engine.state.agents.count == 2)
            let second = try #require(host.engine.state.agents.first { $0.id != first })
            #expect(second.title.hasPrefix("Check it: "))
            #expect(try host.session(second.id).work.lineage == [a.id])
        }
    }

    @Test func notificationsReachTheApp() async throws {
        try await withHost(TestHost()) { host in
            var notified: [Activity] = []
            host.engine.onNotify = { notified.append($0) }
            let trigger = try await host.add(Trigger(name: "Tell me", isOn: true, when: .agent(.init(moment: .fails)), then: .notify(text: "{{title}} broke: {{details}}")))
            let id = try await host.start("error Bad key")
            try await host.wait("the notification") { !notified.isEmpty }
            #expect(notified.map(\.text) == ["error Bad key broke: Bad key"])
            #expect(notified.first?.kind == .fired && notified.first?.triggerID == trigger.id && notified.first?.agentID == id)
            #expect(host.engine.state.recent.contains { $0 == notified.first })
        }
    }

    @Test func draftingAStandingAnswerWorksBeforeAndAfterReplying() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask Which color?")
            try await host.wait(id, .waiting)
            for _ in 0..<2 {
                guard case .draft(let draft) = try await host.client.perform(.draftStandingAnswer(id, answer: "Blue")) else { Issue.record("No draft"); return }
                let question = "Which color?\n- Red: warm\n- Blue: cool"
                #expect(draft.trigger.when == asking("about \(question)", example: question))
                if host.agent(id).state == .waiting { try await host.reply(id, .text("Blue")); try await host.wait(id, .finished) }
            }
            let permission = try await host.start("permit ls")
            try await host.wait(permission, .waiting)
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.draftStandingAnswer(permission, answer: "Yes")) }
        }
    }

    // MARK: Triggers

    @Test func triggersAreCheckedBeforeTheyAreTurnedOn() async throws {
        try await withHost(TestHost()) { host in
            func trigger(_ when: Trigger.Condition, _ then: Trigger.Action, isOn: Bool = true) -> Trigger { Trigger(name: "T", isOn: isOn, when: when, then: then) }
            let bad = [
                trigger(.jira(query: "x"), .reply(text: "Yes")),
                trigger(.jira(query: "x"), .reply(text: "Yes"), isOn: false),
                trigger(.jira(query: "x"), .startAgent(AgentPlan(prompt: "x", projectPath: ""))),
                trigger(.jira(query: "x"), .startAgent(AgentPlan(prompt: "x", projectPath: "/no/such/folder"))),
                trigger(.jira(query: "x"), .startAgent(AgentPlan(prompt: " ", projectPath: host.project))),
                trigger(.github(query: " "), .notify(text: "x")),
                trigger(.schedule(.init(hour: 25, minute: 0)), .morningSummary),
                trigger(.schedule(.init(hour: 8, minute: 0, weekdays: [])), .morningSummary),
                trigger(asking(), .reply(text: " ")),
            ]
            for trigger in bad { await #expect(throws: HostError.self) { try await host.add(trigger) } }
            #expect(host.engine.state.triggers.isEmpty)
            // Unfinished is fine as long as it is off.
            let draft = try await host.add(trigger(.jira(query: "x"), .startAgent(AgentPlan(prompt: "x", projectPath: "")), isOn: false))
            #expect(host.engine.state.triggers.map(\.trigger) == [draft])
            _ = try await host.client.perform(.deleteTrigger(draft.id))
            #expect(host.engine.state.triggers.isEmpty)
        }
    }

    @Test func theWatchersNewsIsKept() async throws {
        try await withHost(TestHost()) { host in
            let trigger = try await host.add(ticketTrigger(host))
            host.watcher.onFire?(trigger, ticket())
            let fired = try #require(host.engine.state.triggers.first?.lastFired)
            var stale = trigger
            stale.name = "Old name"
            host.watcher.onStatus?(TriggerStatus(trigger: stale, lastChecked: .now, matchCount: 3, problem: "Signed out"))
            let status = try #require(host.engine.state.triggers.first)
            #expect(status.trigger == trigger && status.matchCount == 3 && status.problem == "Signed out" && status.lastFired == fired)
        }
    }

    @Test func startersWaitForClaudeBeforeTurningOn() async throws {
        let summary = Trigger(name: "Morning summary", isOn: true, when: .schedule(.init(hour: 8, minute: 30)), then: .morningSummary)
        let tickets = Trigger(name: "Tickets", when: .jira(query: "x"), then: .notify(text: "x"))
        let host = try TestHost(starters: [summary, tickets], starting: false)
        host.services.claudeWorks.withLock { $0 = false }
        host.engine.start()
        try await withHost(host) { host in
            _ = try await host.client.perform(.refreshServices)
            #expect(host.engine.state.triggers.map(\.trigger.isOn) == [false, false])
            host.services.claudeWorks.withLock { $0 = true }
            _ = try await host.client.perform(.refreshServices)
            #expect(host.engine.state.triggers.map(\.trigger.isOn) == [true, false])
            #expect(host.watcher.watched.filter(\.isOn).map(\.id) == [summary.id])
        }
    }

    @Test func signingInTriesTriggersAgainAtOnce() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.refreshServices)
            var calls = host.watcher.watchCalls
            _ = try await host.client.perform(.refreshServices)
            #expect(host.watcher.watchCalls == calls)
            _ = try await host.client.perform(.signInToJira(site: "acme", email: "me@example.com", token: "x"))
            #expect(host.watcher.watchCalls > calls)
            // As after “gh auth login” and Check Again.
            host.services.claudeWorks.withLock { $0 = false }
            _ = try await host.client.perform(.refreshServices)
            calls = host.watcher.watchCalls
            host.services.claudeWorks.withLock { $0 = true }
            _ = try await host.client.perform(.refreshServices)
            #expect(host.watcher.watchCalls > calls)
        }
    }

    // MARK: Which project

    private func pull(_ repo: String) -> TriggerEvent {
        TriggerEvent(id: repo, title: "Add export", url: URL(string: "https://github.com/\(repo)/pull/212"), fields: ["repo": repo, "number": "212", "key": "x#212"], summary: "Pull request x#212 from sam")
    }

    @Test func aPullRequestIsReviewedInItsOwnProject() async throws {
        try await withHost(TestHost()) { host in
            let website = host.root.appending(path: "website").path
            try FileManager.default.createDirectory(atPath: website, withIntermediateDirectories: true)
            _ = try await host.client.perform(.addProject(path: host.project))
            _ = try await host.client.perform(.addProject(path: website))
            host.git.set { $0.repositories = [host.project: ["sam/shop", "acme/website"], website: ["Acme/Website"]] }
            let trigger = try await host.add(Trigger(name: "Review", isOn: true, when: .github(query: "x"), then: .startAgent(AgentPlan(prompt: "say Reviewed", projectPath: "", usesWorktree: false))))
            host.watcher.onFire?(trigger, pull("acme/website"))
            try await host.wait("the agent") { host.engine.state.agents.first?.state == .finished }
            #expect(host.engine.state.agents.first?.projectPath == website)
            #expect(host.engine.state.recent.first { $0.kind == .fired }?.url?.absoluteString == "https://github.com/acme/website/pull/212")
        }
    }

    @Test func aRepositoryRenamedSinceItWasClonedIsFound() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.git.set { $0.repositories = [host.project: ["sam/old-shop"]]; $0.currentRepositories = [host.project: "Acme/Shop"] }
            let trigger = try await host.add(Trigger(name: "Review", isOn: true, when: .github(query: "x"), then: .startAgent(AgentPlan(prompt: "say Reviewed", projectPath: "", usesWorktree: false))))
            host.watcher.onFire?(trigger, pull("acme/shop"))
            try await host.wait("the agent") { host.engine.state.agents.first?.state == .finished }
            #expect(host.engine.state.agents.first?.projectPath == host.project)
        }
    }

    @Test func withoutAProjectForItAnAgentWaits() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.addProject(path: host.project))
            host.git.set { $0.repositories = [host.project: ["sam/shop"]] }
            let trigger = try await host.add(Trigger(name: "Review", isOn: true, when: .github(query: "x"), then: .startAgent(AgentPlan(prompt: "say Reviewed", projectPath: ""))))
            host.watcher.shown = TriggerPreview(matches: ["sam/shop", "acme/tools"].map { .init(id: $0, title: $0, url: URL(string: "https://github.com/\($0)/pull/1")) })
            guard case .preview(let preview) = try await host.client.perform(.previewTrigger(trigger)) else { Issue.record("No preview"); return }
            #expect(preview.matches.map(\.note) == [nil, "acme/tools isn’t one of your projects"])
            host.watcher.onFire?(trigger, pull("acme/tools"))
            try await host.wait("the agent") { !host.engine.state.agents.isEmpty }
            let id = host.engine.state.agents[0].id
            #expect(host.agent(id).state == .waiting && host.agent(id).activity == "Add acme/tools as a project first")
            await #expect(throws: HostError.self) { try await host.reply(id, .allow) }
            #expect(host.agent(id).state == .waiting && host.launches.isEmpty)

            let tools = host.root.appending(path: "tools").path
            try FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
            host.git.set { $0.repositories[tools] = ["acme/tools"] }
            _ = try await host.client.perform(.addProject(path: tools))
            // The row and the card no longer ask for what is there.
            try await host.wait("the project") { host.agent(id).activity == "Wants to start" }
            #expect(host.agent(id).missingRepository == nil && host.agent(id).projectPath == tools && host.launches.isEmpty)
            try await host.reply(id, .allow)
            try await host.wait(id, .finished)
            #expect(host.agent(id).projectPath == tools && host.agent(id).workingPath.hasPrefix(tools))
        }
    }

    // MARK: After a restart

    @Test func whatCannotBeReadIsSaidAndComesBack() async throws {
        let before = try TestHost(starting: false), files = FileManager.default
        let folder = before.root.appending(path: "store/agents")
        for (id, isWhole) in [(UUID(), true), (UUID(), false)] {
            let agent = Agent(id: id, title: "Fix the cart", reason: .person(device: nil), state: .finished, activity: "Done", projectPath: before.project, unpushed: .init(files: 1, commits: 0))
            let mine = folder.appending(path: id.uuidString)
            try files.createDirectory(at: mine, withIntermediateDirectories: true)
            var text = String(decoding: try Storage.encoder.encode(SavedAgent(agent: agent, work: .init())), as: UTF8.self)
            // As saved before Redcar counted these.
            for key in ["away", "stashes", "inside", "isUnsure"] { text.replace(try Regex("\"\(key)\" : (0|false),?\\s*"), with: "") }
            text.replace(/,(\s*})/) { $0.1 }
            if !isWhole { text = "{" }
            try text.write(to: mine.appending(path: "agent.json"), atomically: true, encoding: .utf8)
        }
        let broken = try await before.restarted(starting: false)
        #expect(broken.engine.state.agents.map(\.unpushed) == [.init(files: 1, commits: 0)])
        #expect(broken.engine.state.recent.count { $0.kind == .problem && $0.text.hasPrefix("Redcar can’t read 1 saved agent.") } == 1)
        // A version that can read it, for which the file stands as it was.
        let whole = try #require(broken.engine.state.agents.first)
        let lost = try #require(Storage(root: before.root.appending(path: "store")).setAside().first)
        var again = whole
        again.id = try #require(UUID(uuidString: String(lost.split(separator: "/")[1])))
        try Storage.encoder.encode(SavedAgent(agent: again, work: .init())).write(to: before.root.appending(path: "store/" + lost))
        try await withHost(broken.restarted(starting: false)) { host in
            #expect(host.engine.state.agents.count == 2)
            #expect(host.engine.state.recent.count { $0.kind == .problem } <= 1)
        }
    }

    @Test func oneTriggerThatCannotBeReadCostsNoOther() async throws {
        let before = try TestHost(starters: [Trigger(name: "Starter", when: .jira(query: "x"), then: .notify(text: "y"))], starting: false)
        let mine = try await before.add(Trigger(name: "Mine", when: .github(query: "is:pr"), then: .notify(text: "A pull request")))
        before.engine.disk.flush()
        let file = before.root.appending(path: "store/triggers.json")
        var saved = try Storage.decoder.decode([JSONValue].self, from: Data(contentsOf: file))
        try #require(saved.count == 2)
        guard case .object(var status) = saved[0], case .object(var trigger)? = status["trigger"] else { Issue.record("Not a trigger"); return }
        trigger["when"] = ["fullMoon": [:]]
        status["trigger"] = .object(trigger)
        saved[0] = .object(status)
        let odd = saved[0]
        await before.engine.shutdown()
        try Storage.encoder.encode(saved).write(to: file)

        let host = try await before.restarted(starting: false)
        #expect(host.engine.state.triggers.map(\.trigger.name) == ["Mine"])
        #expect(host.engine.state.recent.contains { $0.kind == .problem && $0.text.hasPrefix("Redcar can’t read some of your triggers.") })
        // Deleting the rest leaves it alone, and nothing is said a second time.
        _ = try await host.client.perform(.deleteTrigger(mine.id))
        try await withHost(host.restarted(starting: false)) { host in
            #expect(host.engine.state.triggers.isEmpty)
            #expect(host.engine.state.recent.count { $0.kind == .problem } == 1)
            let left = try Storage.decoder.decode([JSONValue].self, from: Data(contentsOf: file))
            #expect(left == [odd])
        }
    }

    @Test func workThatWasCutOffCanBeResumed() async throws {
        let before = try TestHost()
        let id = try await before.start("slow")
        try await before.wait("the tool") { before.agent(id).activity == "Running the tests" }
        try await before.say(id, "say Then this")
        try await withHost(before.restarted()) { host in
            #expect(host.agent(id).state == .stopped)
            #expect(host.agent(id).activity == "Redcar quit while it was working")
            #expect(host.agent(id).queuedMessages == ["say Then this"])
            #expect(try await host.transcript(id).contains { if case .tool(let use) = $0.kind { use.status == .failed } else { false } })
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .finished)
            // The message written before quitting is what it carries on with.
            #expect(host.agent(id).outcome == "Then this")
            #expect(host.launches.last?.contains("--resume") == true)
        }
    }

    @Test func aQuestionSurvivesARestart() async throws {
        let before = try TestHost()
        let id = try await before.start("ask Which color?")
        try await before.wait(id, .waiting)
        let request = before.agent(id).request
        try await withHost(before.restarted()) { host in
            #expect(host.agent(id).state == .waiting && host.agent(id).request == request)
            #expect(host.launches.count == 1)
            try await host.reply(id, .answers(["Which color?": ["Blue"]]))
            try await host.wait(id, .finished)
            #expect(host.said.last == "You asked me with AskUserQuestion: “Which color?” (Red / Blue). My answer: Blue. Continue.")
            #expect(host.launches.last?.contains("--resume") == true)
            let said = try await host.transcript(id).compactMap { if case .user(let text, _, _) = $0.kind { text } else { nil } }
            #expect(said == ["ask Which color?", "Blue"])
        }
    }

    @Test func permissionsAndPlansSurviveToo() async throws {
        let before = try TestHost()
        let permission = try await before.start("permit mkdir a")
        let plan = try await before.start("plan Build it", mode: .plan)
        let start = try await before.start("say Hello", asksFirst: true)
        try await before.wait(permission, .waiting)
        try await before.wait(plan, .waiting)
        try await withHost(before.restarted()) { host in
            #expect([permission, plan, start].allSatisfy { host.agent($0).state == .waiting })
            try await host.reply(permission, .allow)
            try await host.wait(permission, .finished)
            #expect(host.said.contains { $0.contains("mkdir a") && $0.contains("My answer: yes") })
            try await host.reply(plan, .allow)
            try await host.wait(plan, .finished)
            #expect(host.said.contains { $0.contains("Build it") && $0.contains("I approve it") })
            #expect(host.agent(plan).permissionMode == .manual)
            try await host.reply(start, .allow)
            try await host.wait(start, .finished)
        }
    }

    /// Claude has to ask again, but the person has already said yes to exactly that.
    @Test func aYesAfterARestartIsNotAskedForTwice() async throws {
        let before = try TestHost()
        let same = try await before.start("permit again")
        let different = try await before.start("permit other")
        try await before.wait(same, .waiting)
        try await before.wait(different, .waiting)
        try await withHost(before.restarted()) { host in
            try await host.reply(same, .allow)
            try await host.wait(same, .finished)
            #expect(host.decisions.map { $0["behavior"] } == ["allow"])
            try await host.reply(different, .allow)
            try await host.wait("the other question") {
                if case .permission(let permission)? = host.agent(different).request?.kind { permission.detail == "rm -rf everything" } else { false }
            }
            #expect(host.agent(different).state == .waiting && host.decisions.count == 1)
        }
    }

    @Test func aClaudeThatDiesWhileAskingCanStillBeAnswered() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask Which color?")
            try await host.wait(id, .waiting)
            kill(try #require(host.processIDs.first), SIGKILL)
            try await host.wait("the exit") { (try? host.session(id).isLive) == false }
            #expect(host.agent(id).state == .waiting)
            try await host.reply(id, .answers(["Which color?": ["Red"]]))
            try await host.wait(id, .finished)
            #expect(host.said.last?.contains("My answer: Red") == true)
        }
    }

    @Test func everythingIsStillThereAfterARestart() async throws {
        let before = try TestHost()
        let id = try await before.start("say Hello")
        try await before.wait(id, .finished)
        let trigger = try await before.add(ticketTrigger(before))
        _ = try await before.client.perform(.writeSummaryNow)
        try await before.wait("the summary") { before.engine.state.summaries.first?.state == .ready }
        _ = try await before.client.perform(.retitle(id, "  A better \n name "))
        let transcript = try await before.transcript(id)
        let old = before.engine.state
        try await withHost(before.restarted()) { host in
            let new = host.engine.state
            #expect(new.host.id == old.host.id)
            #expect(new.agents.map(\.title) == ["A better name"] && new.agents.first?.outcome == "Hello" && new.agents.first?.isUnread == true)
            #expect(new.triggers.map(\.trigger.id) == [trigger.id])
            #expect(new.recent.map(\.id) == old.recent.map(\.id))
            #expect(new.summaries.map(\.headline) == ["All quiet"])
            #expect(new.projects.map(\.path) == old.projects.map(\.path))
            let kept = try await host.transcript(id)
            #expect(kept.map(\.kind) == transcript.map(\.kind))
        }
    }

    @Test func aHalfWrittenLineLosesOnlyItself() async throws {
        let before = try TestHost()
        let id = try await before.start("say Hello")
        try await before.wait(id, .finished)
        await before.engine.shutdown()
        let file = before.root.appending(path: "store/agents/\(id.uuidString)/transcript.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"half","kind":{"assis"#.utf8))
        try handle.close()
        try await withHost(TestHost(reusing: before)) { host in
            #expect(try await host.transcript(id).count == 2)
            try await host.say(id, "say More")
            try await host.wait("the reply") { host.agent(id).outcome == "More" }
            host.engine.disk.flush()
            #expect(await host.engine.disk.loadTranscript("agents/\(id.uuidString)/transcript.jsonl").count == 4)
        }
    }

    // MARK: Summaries, projects, removal

    @Test func summariesAreWrittenOneAtATimeAndKeptThirtyDays() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 8, minute: 30)))
        let host = try TestHost(now: { now }, starting: false)
        host.engine.publish(.summary(MorningSummary(date: now.addingTimeInterval(-40 * 24 * 3600), since: now, state: .ready)))
        host.engine.start()
        try await withHost(host) { host in
            _ = try await host.client.perform(.writeSummaryNow)
            _ = try await host.client.perform(.writeSummaryNow)
            #expect(host.engine.state.summaries.map(\.state) == [.writing])
            try await host.wait("the summary") { host.engine.state.summaries.first?.state == .ready }
            #expect(host.summaries.calls.withLock { $0 } == 1)
            #expect(host.engine.state.recent.first?.kind == .summary)
            // 9 March 2026 is a Monday.
            #expect(host.engine.state.summaries.first?.since == calendar.date(from: DateComponents(year: 2026, month: 3, day: 6)))
            host.summaries.problem.withLock { $0 = "Claude is signed out." }
            _ = try await host.client.perform(.writeSummaryNow)
            try await host.wait("the failure") { host.engine.state.summaries.first?.state == .failed("Claude is signed out.") }
            #expect(host.engine.state.summaries.count == 2)
        }
    }

    @Test func removingIsRefusedWhenItWouldLoseWork() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("ask Which color?", worktree: true)
            try await host.wait(id, .waiting)
            host.git.set { $0.removalProblem = "There are 2 commits that aren’t pushed." }
            await #expect(throws: HostError("There are 2 commits that aren’t pushed.")) { _ = try await host.client.perform(.remove(id, deletingWorktree: true)) }
            // Nothing is gone, and the question can still be answered.
            #expect(host.agent(id).state == .waiting)
            try await host.reply(id, .text("Blue"))
            try await host.wait(id, .finished)

            host.git.set { $0.removalProblem = nil }
            let folder = host.agent(id).workingPath
            host.git.set { $0.kept = "Redcar kept its branch." }
            _ = try await host.client.perform(.remove(id, deletingWorktree: true))
            #expect(host.engine.state.agents.isEmpty)
            #expect(host.engine.state.recent.first?.text == "Redcar kept its branch.")
            #expect(host.git.behaviour.removed == [folder])
            host.engine.disk.flush()
            #expect(!FileManager.default.fileExists(atPath: host.root.appending(path: "store/agents/\(id.uuidString)").path))

            let busy = try await host.start("slow")
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.remove(busy, deletingWorktree: false)) }
        }
    }

    @Test func whatIsSentIsWhatThisViewerWasShown() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say Hello", worktree: true)
            try await host.wait(id, .finished)
            let commands: [HostCommand] = [.commit(id, message: "x"), .push(id), .openPullRequest(id, title: "x", body: "", draft: true)]
            for command in commands { await #expect(throws: HostError.self) { _ = try await host.client.perform(command) } }
            // What was shown on another device doesn't count here.
            _ = try await host.engine.client(deviceName: "Phone").perform(.loadShipPlan(id))
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.push(id)) }
            guard case .shipPlan(let plan) = try await host.client.perform(.loadShipPlan(id)) else { Issue.record("No plan"); return }
            for command in commands { _ = try await host.client.perform(command) }
            #expect(host.git.behaviour.shipped == [plan, plan, plan])
        }
    }

    @Test func pullRequestsAreAskedForTogetherAndOnlyWhenNeeded() async throws {
        let pull = Agent.PullRequest(number: 3, url: try #require(URL(string: "https://example.com/3")), state: .merged)
        try await withHost(TestHost()) { host in
            let plain = try await host.start("say Hello")
            try await host.wait(plain, .finished)
            try await host.wait("the change count") { host.agent(plain).changes != nil }
            #expect(host.git.behaviour.pullCalls == 0)
            host.git.set { $0.pulls = ["redcar/say-branch": pull] }
            let own = try await host.start("say Branch", worktree: true)
            try await host.wait("the pull request") { host.agent(own).pullRequest == pull }
        }
    }

    @Test func searchingIsOnlyForKnownFolders() async throws {
        try await withHost(TestHost()) { host in
            await #expect(throws: HostError.self) { _ = try await host.client.perform(.searchFiles(folder: "/etc", query: "passwd")) }
            _ = try await host.client.perform(.addProject(path: host.project + "/"))
            #expect(try await host.client.perform(.searchFiles(folder: host.project, query: "a")) == .files(["a"]))
        }
    }
}
#endif
