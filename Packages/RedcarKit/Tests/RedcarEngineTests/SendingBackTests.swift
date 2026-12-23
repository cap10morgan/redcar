#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// What happens to a pull request goes back to the agent that made it.
@MainActor
@Suite struct SendingBackTests {
    private let address = "https://github.com/acme/shop/pull/12"

    private func failing(_ url: String? = nil) -> TriggerEvent {
        TriggerEvent(id: url ?? address, title: "Fix the cart", url: URL(string: url ?? address), fields: ["repo": "acme/shop", "number": "12", "key": "shop#12"], summary: "Pull request shop#12 from sam")
    }

    private func checks(_ host: TestHost, says prompt: String = "say Fixed", asksFirst: Bool = false, tellsAuthor: Bool = true) async throws -> Trigger {
        try await host.add(Trigger(name: "Fix checks", isOn: true, when: .github(query: "is:pr author:@me status:failure"),
                                   then: .startAgent(AgentPlan(prompt: prompt, projectPath: host.project, usesWorktree: false, asksFirst: asksFirst, goesToAuthor: tellsAuthor))))
    }

    /// Works in the project folder itself, and opens the pull request with `gh`.
    private func author(_ host: TestHost, _ url: String? = nil) async throws -> Agent.ID {
        let id = try await host.start("opens \(url ?? address)")
        try await host.wait(id, .finished)
        return id
    }

    private func isAlone(_ host: TestHost) -> Bool { host.engine.state.agents.count == 1 }

    @Test func theAgentThatOpenedItCarriesOn() async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host), session = host.agent(id).claudeSession, trigger = try await checks(host)
            // However the address is written.
            await host.watcher.fire(trigger, failing("https://github.com/Acme/Shop/pull/12/files"))
            try await host.wait("the answer") { host.agent(id).outcome == "Fixed" && host.agent(id).state == .finished }
            #expect(isAlone(host) && host.agent(id).claudeSession == session)
            let sent = try #require(host.said.last)
            #expect(sent.hasPrefix("This is about a pull request you made.") && sent.hasSuffix("\n\nsay Fixed"))
            let items = try await host.transcript(id)
            #expect(items.contains { $0.kind == .user(text: sent, answeredBy: "Fix checks", imageCount: 0) })
            let fired = try #require(host.engine.state.recent.first { $0.kind == .fired })
            #expect(fired.agentID == id && fired.triggerID == trigger.id && fired.text == "Pull request shop#12 from sam")
            #expect(host.engine.state.triggers.first?.lastFired != nil)
        }
    }

    /// Whether Redcar has asked GitHub about it yet or not, and also on a branch that Claude named itself.
    @Test(arguments: ["redcar/say-hello", "fix-the-cart"]) func itIsKnownByTheBranch(branch: String) async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say Hello", worktree: true)
            try await host.wait(id, .finished)
            try await host.wait("the first look") { host.git.behaviour.pullCalls > 0 }
            let folder = host.agent(id).workingPath, url = try #require(URL(string: address))
            #expect(folder != host.project)
            host.git.set {
                $0.repositories = [host.project: ["Acme/shop"]]
                $0.branches = [folder: branch]
                $0.pulls = [branch: .init(number: 12, url: url, state: .open)]
            }
            let trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the answer") { host.agent(id).outcome == "Fixed" }
            #expect(isAlone(host))
        }
    }

    @Test func someoneElsesPullRequestStartsANewAgent() async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host, "https://github.com/acme/shop/pull/11"), trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            #expect(host.engine.state.agents.count == 2)
            try await host.wait("the new agent") { host.engine.state.agents.last?.state == .finished }
            #expect(host.said.last == "say Fixed" && host.agent(id).outcome == "Opened it")
        }
    }

    @Test(arguments: [(true, true), (false, false)]) func onlyIfTheTriggerSaysSoAndDoesNotAsk(asksFirst: Bool, tellsAuthor: Bool) async throws {
        try await withHost(TestHost()) { host in
            _ = try await author(host)
            let trigger = try await checks(host, asksFirst: asksFirst, tellsAuthor: tellsAuthor)
            await host.watcher.fire(trigger, failing())
            let new = try #require(host.engine.state.agents.last)
            #expect(host.engine.state.agents.count == 2 && (new.state == .waiting) == asksFirst)
            try await host.wait("its end") { asksFirst || host.agent(new.id).state == .finished }
        }
    }

    @Test func aFolderThatIsGoneStartsANewAgent() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("opens \(address)", worktree: true)
            try await host.wait(id, .finished)
            try FileManager.default.removeItem(atPath: host.agent(id).workingPath)
            let trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            #expect(host.engine.state.agents.count == 2)
            try await host.wait("the new agent") { host.engine.state.agents.last?.state == .finished }
        }
    }

    /// Nothing here is an answer to what it asked.
    @Test func aQuestionInWordsStaysOpen() async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host), trigger = try await checks(host)
            try await host.say(id, "say All done. Should I also update the changelog?")
            try await host.wait(id, .waiting)
            let question = try #require(host.agent(id).request)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the work") { host.said.last?.hasSuffix("say Fixed") == true }
            try await host.wait("its end") { try! host.session(id).work.errands == nil && host.agent(id).state == .waiting }
            #expect(isAlone(host) && host.agent(id).request?.id == question.id && host.agent(id).request?.kind == question.kind)
            try await host.reply(id, .text("say Updated it"))
            try await host.wait("the answer") { host.agent(id).state == .finished && host.agent(id).outcome == "Updated it" }
        }
    }

    @Test(arguments: ["permit ls", "ask Which color?", "plan Do it"], [false, true]) func whatWaitsForAYesGoesFirst(what: String, restarts: Bool) async throws {
        var host = try TestHost()
        let id = try await author(host)
        try await host.say(id, what)
        try await host.wait(id, .waiting)
        if restarts { host = try await host.restarted() }
        try await withHost(host) { host in
            let request = try #require(host.agent(id).request), trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            #expect(isAlone(host) && host.agent(id).state == .waiting && host.agent(id).request == request)
            #expect(host.agent(id).queuedMessages.count == 1)
            try await host.reply(id, what.hasPrefix("ask") ? .answers(["Which color?": ["Red"]]) : .allow)
            try await host.wait("the work after it") { host.agent(id).state == .finished && host.agent(id).outcome == "Fixed" }
            #expect(host.agent(id).queuedMessages.isEmpty)
        }
    }

    @Test func itWaitsItsTurnLikeAnyOther() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.saveSettings({ var settings = host.engine.state.settings; settings.maxWorkingAgents = 1; return settings }()))
            let id = try await author(host), trigger = try await checks(host)
            let busy = try await host.start("slow")
            try await host.wait(busy, .working)
            await host.watcher.fire(trigger, failing())
            #expect(host.agent(id).state == .queued)
            _ = try await host.client.perform(.stop(busy))
            try await host.wait("the answer") { host.agent(id).outcome == "Fixed" && host.agent(id).state == .finished }
        }
    }

    @Test func oneThatAPersonStoppedIsLeftAlone() async throws {
        try await withHost(TestHost()) { host in
            var notices: [Activity] = []
            host.engine.onNotify = { notices.append($0) }
            let id = try await author(host), trigger = try await checks(host)
            try await host.say(id, "slow")
            try await host.wait("the work") { host.agent(id).activity.contains("tests") }
            _ = try await host.client.perform(.stop(id))
            // Also while it is still stopping.
            await host.watcher.fire(trigger, failing())
            try await host.wait(id, .stopped)
            await host.watcher.fire(trigger, failing())
            #expect(isAlone(host) && host.agent(id).state == .stopped && notices.count == 2)
            #expect(notices.last?.text == "Pull request shop#12 from sam. “\(host.agent(id).title)” made it and was stopped, so this one is for you.")
            #expect(notices.last?.agentID == id)
            #expect(!host.said.contains { $0.hasSuffix("say Fixed") })
            // A word from the person, and it is back at work.
            try await host.say(id, "say Hello")
            try await host.wait(id, .finished)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the answer") { host.agent(id).outcome == "Fixed" }
        }
    }

    /// Redcar quitting isn't a person saying stop.
    @Test func oneThatWasCutOffCarriesOn() async throws {
        var host = try TestHost()
        let id = try await author(host)
        try await host.say(id, "slow")
        try await host.wait("the work") { host.agent(id).activity.contains("tests") }
        host = try await host.restarted()
        try await withHost(host) { host in
            #expect(host.agent(id).state == .stopped)
            let trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the answer") { host.agent(id).outcome == "Fixed" }
            #expect(isAlone(host))
        }
    }

    @Test func afterThreeTimesItIsThePersons() async throws {
        try await withHost(TestHost()) { host in
            var notices: [Activity] = []
            host.engine.onNotify = { notices.append($0) }
            let id = try await author(host), trigger = try await checks(host)
            @MainActor func sent() -> Int { host.said.count { $0.hasSuffix("say Fixed") } }
            for time in 1...3 {
                await host.watcher.fire(trigger, failing())
                try await host.wait("time \(time)") { sent() == time && host.agent(id).state == .finished }
            }
            await host.watcher.fire(trigger, failing())
            #expect(host.agent(id).state == .finished && sent() == 3 && isAlone(host))
            #expect(notices.map(\.text) == ["Pull request shop#12 from sam. “\(host.agent(id).title)” was sent back to it 3 times in a row, so this one is for you."])
            // Another trigger has its own three.
            var other = trigger
            (other.id, other.name) = (UUID(), "Fix conflicts")
            try await host.add(other)
            await host.watcher.fire(other, failing())
            try await host.wait("the other") { sent() == 4 && host.agent(id).state == .finished }
            try await host.say(id, "say Hello")
            try await host.wait("hello") { host.agent(id).outcome == "Hello" && host.agent(id).state == .finished }
            await host.watcher.fire(trigger, failing())
            try await host.wait("time 5") { sent() == 5 && host.agent(id).state == .finished }
        }
    }

    @Test func aConversationThatIsGoneStartsANewAgent() async throws {
        let first = try TestHost()
        let id = try await author(first)
        await first.engine.shutdown()
        let file = first.root.appending(path: "store/" + SavedAgent.path(id))
        var saved = try Storage.decoder.decode(SavedAgent.self, from: Data(contentsOf: file))
        saved.agent.claudeSession = "00000000-0000-4000-8000-000000000000"
        try Storage.encoder.encode(saved).write(to: file)
        try await withHost(TestHost(reusing: first)) { host in
            let trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the new agent") { host.engine.state.agents.count == 2 && host.engine.state.agents.last?.state == .finished }
            let new = try #require(host.engine.state.agents.last)
            #expect(new.outcome == "Fixed" && new.projectPath == host.project)
            #expect(new.reason == .trigger(id: trigger.id, name: "Fix checks", event: "Pull request shop#12 from sam", url: URL(string: address)))
            #expect(host.agent(id).state == .failed)
            #expect(try host.session(id).work.errands == nil)
        }
    }

    /// The agent that finished is the one it is about, not the one that made the pull request.
    @Test func whatAgentsDoStartsAgentsAsBefore() async throws {
        try await withHost(TestHost()) { host in
            try await host.add(Trigger(name: "Look again", isOn: true, when: .agent(.init(moment: .finishes)), then: .startAgent(AgentPlan(prompt: "say Looked", projectPath: host.project, usesWorktree: false, goesToAuthor: true))))
            _ = try await author(host)
            try await host.wait("the new agent") { host.engine.state.agents.count == 2 && host.engine.state.agents.last?.state == .finished }
        }
    }

    @Test func thePreviewSaysWhoWouldBeTold() async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host), trigger = try await checks(host, says: "say Fixed")
            host.watcher.shown = TriggerPreview(matches: [.init(id: "a", title: "Fix the cart", url: URL(string: address)), .init(id: "b", title: "Other", url: URL(string: "https://github.com/acme/shop/pull/13"))])
            guard case .preview(let preview) = try await host.client.perform(.previewTrigger(trigger)) else { Issue.record("No preview"); return }
            #expect(preview.matches.map(\.author) == [host.agent(id).title, nil])
        }
    }

    // MARK: Addresses

    @Test func addresses() throws {
        func parsed(_ text: String) throws -> PullRequestAddress? { PullRequestAddress(try #require(URL(string: text))) }
        let shop = try #require(try parsed(address))
        #expect(shop.repository == "acme/shop" && shop.number == 12)
        #expect(try parsed("https://GitHub.com/ACME/shop/pull/12#issuecomment-1") == shop)
        #expect(try parsed("https://git.example.com/acme/shop/pull/12")?.repository == "git.example.com/acme/shop")
        for other in ["https://github.com/acme/shop/issues/12", "https://github.com/acme/shop/pulls", "https://github.com/acme/shop", "https://example.atlassian.net/browse/SHOP-1", "mailto:a@example.com"] {
            #expect(try parsed(other) == nil)
        }
        #expect(PullRequestAddress.created(in: "Warning: 1 uncommitted change\n\(address)\n")?.absoluteString == address)
        #expect(PullRequestAddress.created(in: "a pull request for branch \"x\" into branch \"main\" already exists:\n\(address)")?.absoluteString == address)
        #expect(PullRequestAddress.created(in: "See \(address) for more") == nil)
    }

    @Test(arguments: [("gh pr create --fill", true), ("git push && gh -R acme/shop pr create", true), ("gh pr view 12", false), ("gh pr list; echo pr create", false)])
    func commandsThatMakeOne(command: String, isOne: Bool) { #expect(PullRequestAddress.isCreated(by: command) == isOne) }
}
#endif
