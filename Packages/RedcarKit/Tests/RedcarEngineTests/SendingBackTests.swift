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

    /// Has an agent that made it, and that ends its turn with a question.
    private func asking(_ host: TestHost) async throws -> Agent.ID {
        let id = try await author(host)
        try await host.say(id, "say All done. Should I also update the changelog?")
        try await host.wait(id, .waiting)
        return id
    }

    /// Nothing here is an answer to what it asked, so it asks again. Meanwhile it is seen to be at work.
    @Test(arguments: ["say Fixed", "error Overloaded", "say Fixed it. Should I push?", "ask Which color?", "plan Do it"]) func aQuestionInWordsComesBack(work: String) async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.saveSettings({ var settings = host.engine.state.settings; settings.maxWorkingAgents = 1; return settings }()))
            let id = try await asking(host), trigger = try await checks(host, says: work)
            let question = try #require(host.agent(id).request)
            let busy = try await host.start("slow")
            await host.watcher.fire(trigger, failing())
            #expect(host.agent(id).state == .queued && host.agent(id).request == nil)
            _ = try await host.client.perform(.stop(busy))
            @MainActor func isBack() -> Bool { host.agent(id).state == .waiting && host.agent(id).request?.kind == question.kind }
            if !work.hasPrefix("say Fixed") && !work.hasPrefix("error") || work.contains("push") {
                try await host.wait("the other question") { host.agent(id).state == .waiting && host.agent(id).request?.kind != question.kind }
                try await host.reply(id, work.hasPrefix("ask") ? .answers(["Which color?": ["Red"]]) : work.hasPrefix("plan") ? .allow : .text("say No need"))
            }
            try await host.wait("the first question", for: isBack)
            #expect(isAlone(host) || host.engine.state.agents.count == 2)
            #expect(host.agent(id).request?.id != question.id && host.agent(id).isUnread)
            // What came of it is said, though it waits.
            #expect(kinds(host).contains(work.hasPrefix("error") ? .failed : .finished))
            if work == "say Fixed" { #expect(host.agent(id).outcome == "Fixed") }
            try await host.reply(id, .text("say Updated it"))
            try await host.wait("the answer") { host.agent(id).state == .finished && host.agent(id).outcome == "Updated it" }
            #expect(try host.session(id).work.parkedQuestions == nil)
            // Claude did other things in between, so it has to hear what this answers. People see just what they wrote.
            #expect(host.said.last == "You asked me earlier: “All done. Should I also update the changelog?”\n\nMy answer: say Updated it")
            let items = try await host.transcript(id)
            #expect(items.contains { $0.kind == .user(text: "say Updated it", answeredBy: nil, imageCount: 0) })
        }
    }

    @Test func anAnswerForAlwaysIsForTheQuestionThatIsShown() async throws {
        try await withHost(TestHost()) { host in
            let id = try await asking(host), trigger = try await checks(host, says: "say Fixed it. Should I push?")
            await host.watcher.fire(trigger, failing())
            try await host.wait("the other question") { host.agent(id).outcome == "Fixed it. Should I push?" && host.agent(id).state == .waiting }
            try await host.reply(id, .text("say No need"))
            try await host.wait("the first question") { host.agent(id).outcome == "No need" && host.agent(id).state == .waiting }
            #expect(try host.session(id).work.lastQuestion == "All done. Should I also update the changelog?")
        }
    }

    /// It is told not to ask again, but may. Only the very same is that; questions often end in the same few words.
    @Test(arguments: [("All done. Should I go ahead?", true), ("This needs a new package. Should I go ahead?", false)]) func onlyTheSameQuestionIsAskedOnce(again: String, isSame: Bool) async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host), trigger = try await checks(host, says: "say " + again)
            try await host.say(id, "say All done. Should I go ahead?")
            try await host.wait(id, .waiting)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the errand's question") { host.said.last?.hasSuffix(again) == true && host.agent(id).state == .waiting && host.agent(id).outcome == again }
            #expect(host.said.last?.contains("What you asked me before is still open.") == true)
            try await host.reply(id, .text("say Did it"))
            try await host.wait("what follows") { host.agent(id).outcome == "Did it" && [.waiting, .finished].contains(host.agent(id).state) }
            #expect(host.agent(id).request?.kind == (isSame ? nil : .message("All done. Should I go ahead?")))
        }
    }

    /// Resume is what sends it then. The question would be in its way.
    @Test func whatClaudeWasNotToldGoesBeforeTheQuestion() async throws {
        let first = try TestHost()
        let id = try await asking(first)
        try await withHost(first.restarted()) { host in
            var settings = host.engine.state.settings
            settings.claudePath = "missing"
            _ = try await host.client.perform(.saveSettings(settings))
            let trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            try await host.wait(id, .failed)
            settings.claudePath = ""
            _ = try await host.client.perform(.saveSettings(settings))
            _ = try await host.client.perform(.resume(id))
            try await host.wait("the question") { host.agent(id).state == .waiting && host.agent(id).outcome == "Fixed" }
        }
    }

    private func kinds(_ host: TestHost) -> [Activity.Kind] { host.engine.state.recent.map(\.kind) }

    @Test func stoppingWhatItWasSentBackForLeavesItsQuestion() async throws {
        try await withHost(TestHost()) { host in
            let id = try await asking(host), trigger = try await checks(host, says: "slow")
            await host.watcher.fire(trigger, failing())
            try await host.wait("the work") { host.agent(id).activity.contains("tests") }
            _ = try await host.client.perform(.stop(id))
            try await host.wait(id, .waiting)
            #expect(host.agent(id).request?.kind == .message("All done. Should I also update the changelog?"))
            // It was stopped all the same.
            await host.watcher.fire(trigger, failing())
            #expect(host.agent(id).state == .waiting && host.engine.state.recent.first?.needsYou == true)
        }
    }

    @Test func aQuestionSurvivesQuittingInTheMiddle() async throws {
        var host = try TestHost()
        let id = try await asking(host), trigger = try await checks(host, says: "slow")
        await host.watcher.fire(trigger, failing())
        try await host.wait("the work") { host.agent(id).activity.contains("tests") }
        host = try await host.restarted()
        try await withHost(host) { host in
            // That it was cut off can be seen, and carrying on ends with the question.
            #expect(host.agent(id).state == .stopped && !host.agent(id).activity.contains("Stopped by"))
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .waiting)
            #expect(host.agent(id).request?.kind == .message("All done. Should I also update the changelog?"))
        }
    }

    /// The process lives on after a turn, and Claude may take one by itself while the agent is in the queue.
    @Test func aTurnOfItsOwnDoesNotCostIt() async throws {
        try await withHost(TestHost()) { host in
            _ = try await host.client.perform(.saveSettings({ var settings = host.engine.state.settings; settings.maxWorkingAgents = 1; return settings }()))
            let id = try await author(host), trigger = try await checks(host)
            try await host.say(id, "wakeup task")
            try await host.wait("the end of its turn") { host.agent(id).outcome == "Back later" && host.agent(id).state == .finished }
            let busy = try await host.start("slow")
            #expect(host.agent(busy).state == .working)
            await host.watcher.fire(trigger, failing())
            #expect(host.agent(id).state == .queued)
            try await host.wait("the work") { host.agent(id).outcome == "Fixed" && host.agent(id).state == .finished }
            #expect(host.said.count { $0.hasSuffix("say Fixed") } == 1)
            #expect(try host.session(id).work.outbox.isEmpty && host.session(id).work.errands == nil)
        }
    }

    @Test func takingAnAnswerBackWhileItIsSentBackKeepsTheQuestion() async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host), trigger = try await checks(host, says: "slow")
            // The question stays while Claude does something of its own, so an answer has to wait.
            try await host.say(id, "aside works All done. Should I also update the changelog?")
            try await host.wait("the work beside it") { host.said.count == 2 && host.agent(id).state == .waiting }
            try await Task.sleep(for: .milliseconds(500))
            try await host.reply(id, .text("Yes please"))
            await host.watcher.fire(trigger, failing())
            _ = try await host.client.perform(.unqueueMessage(id, "Yes please"))
            #expect(try host.session(id).work.parkedQuestions?.count == 1)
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
            #expect(notices.last?.text == "Pull request shop#12 from sam is left to you. “\(host.agent(id).title)” made it, but was stopped by you.")
            #expect(notices.last?.agentID == id && notices.last?.needsYou == true)
            host.watcher.shown = TriggerPreview(matches: [.init(id: "a", title: "Fix the cart", url: URL(string: address))])
            guard case .preview(let preview) = try await host.client.perform(.previewTrigger(trigger)) else { Issue.record("No preview"); return }
            #expect(preview.matches[0].note == "Redcar would leave this one to you. “\(host.agent(id).title)” made it, but was stopped by you.")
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
            // What it was in the middle of isn't forgotten.
            #expect(host.said.last?.contains("You were interrupted in what you did before. Carry on with that when this is done.") == true)
        }
    }

    /// Nor does what Claude does by itself, or quitting at once, undo a person's Stop.
    @Test(arguments: [false, true]) func stoppedStaysStopped(quits: Bool) async throws {
        var host = try TestHost()
        let id = try await author(host), trigger = try await checks(host)
        try await host.say(id, quits ? "linger" : "behind")
        try await host.wait("the work") { host.agent(id).activity.contains("tests") }
        _ = try await host.client.perform(.interrupt(id))
        if quits { host = try await host.restarted() } else { try await host.wait("its own turn") { host.agent(id).outcome == "The build is done" } }
        try await withHost(host) { host in
            await host.watcher.fire(trigger, failing())
            #expect(isAlone(host) && host.engine.state.recent.first?.needsYou == true)
            #expect(!host.said.contains { $0.hasSuffix("say Fixed") })
        }
    }

    /// Earlier builds said it only in words.
    @Test(arguments: [("Stopped by you", true), ("Stopped by Sam’s iPhone", true), ("Redcar quit while it was working", false)]) func whoStoppedItIsKnownFromOldFilesToo(words: String, isHeld: Bool) async throws {
        let first = try TestHost()
        let id = try await author(first), trigger = try await checks(first)
        try await edit(first, id) { $0.agent.state = .stopped; $0.agent.activity = words }
        try await withHost(TestHost(reusing: first)) { host in
            await host.watcher.fire(trigger, failing())
            #expect((host.agent(id).state == .stopped) == isHeld)
            if !isHeld { try await host.wait(id, .finished) }
        }
    }

    @Test func aWordRightAfterStoppingCounts() async throws {
        try await withHost(TestHost()) { host in
            let id = try await author(host)
            try await host.say(id, "slow")
            try await host.wait("the work") { host.agent(id).activity.contains("tests") }
            _ = try await host.client.perform(.stop(id))
            try await host.say(id, "say Hello")
            try await host.wait("hello") { host.agent(id).outcome == "Hello" }
            #expect(try !host.session(id).isHeld)
        }
    }

    /// Changes what is saved of an agent, as if an earlier build had left it.
    private func edit(_ host: TestHost, _ id: Agent.ID, _ change: (inout SavedAgent) -> Void) async throws {
        await host.engine.shutdown()
        let file = host.root.appending(path: "store/" + SavedAgent.path(id))
        var saved = try Storage.decoder.decode(SavedAgent.self, from: Data(contentsOf: file))
        change(&saved)
        try Storage.encoder.encode(saved).write(to: file)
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
            #expect(notices.map(\.text) == ["Pull request shop#12 from sam is left to you. “\(host.agent(id).title)” made it, and has been sent back to it 3 times without a word from you."])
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

    private static let gone = "00000000-0000-4000-8000-000000000000"

    @Test(arguments: [false, true]) func aConversationThatIsGoneStartsANewAgent(asks: Bool) async throws {
        let first = try TestHost()
        let id = try await asks ? asking(first) : author(first)
        try await edit(first, id) { $0.agent.claudeSession = Self.gone }
        try await withHost(TestHost(reusing: first)) { host in
            let trigger = try await checks(host)
            await host.watcher.fire(trigger, failing())
            try await host.wait("the new agent") { host.engine.state.agents.count == 2 && host.engine.state.agents.last?.state == .finished }
            let new = try #require(host.engine.state.agents.last)
            #expect(new.outcome == "Fixed" && new.projectPath == host.project)
            #expect(new.reason == .trigger(id: trigger.id, name: "Fix checks", event: "Pull request shop#12 from sam", url: URL(string: address)))
            // Nobody is left who could be answered.
            #expect(host.agent(id).state == .failed && host.agent(id).request == nil)
            #expect(try host.session(id).work.errands == nil && host.session(id).work.parkedQuestions == nil)
            await #expect(throws: HostError.self) { try await host.say(id, "Yes") }
        }
    }

    /// Quitting may come between finding out and starting the new one.
    @Test func whatNobodyTookOverIsDoneTheNextTime() async throws {
        let first = try TestHost()
        let id = try await author(first), trigger = try await checks(first)
        let plan = AgentPlan(prompt: "say Fixed", projectPath: first.project, usesWorktree: false, goesToAuthor: true)
        try await edit(first, id) {
            $0.agent.claudeSession = nil
            $0.work.errands = [.init(trigger: trigger.id, name: trigger.name, job: .init(plan: plan, template: plan.prompt, event: failing()), message: "gone")]
        }
        try await withHost(TestHost(reusing: first)) { host in
            try await host.wait("the new agent") { host.engine.state.agents.count == 2 && host.engine.state.agents.last?.outcome == "Fixed" }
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
    }

    /// Texts and other commands can name pull requests that aren't this agent's.
    @Test func onlyWhatWasMadeCounts() throws {
        let shop = PullRequestAddress(try #require(URL(string: address)))
        func made(_ command: String, _ output: String) -> PullRequestAddress? { PullRequestAddress.created(by: command, printing: output) }
        #expect(made("gh pr create --fill", "Warning: 1 uncommitted change\n\(address)\n") == shop)
        #expect(made("gh pr create --fill", "a pull request for branch \"x\" into branch \"main\" already exists:\n\(address)") == shop)
        #expect(made("gh pr create --fill", "See \(address) for more") == nil)
        #expect(made("gh pr create --fill", "\(address)#issuecomment-9") == nil)
        #expect(made("cat notes; gh pr create", "https://github.com/acme/shop/pull/3\n\(address)") == nil)
        #expect(made("gh pr view 12", address) == nil)
    }

    @Test(arguments: [
        ("gh pr create --fill", true), ("cd shop && git push -u origin x && gh -R acme/shop pr create", true), ("GH_TOKEN=x /opt/homebrew/bin/gh pr create \\\n  --draft", true),
        ("gh pr create --title \"Don't stop\" --body \"$(cat <<'EOF'\nIt's \"done\".\ngh pr view 3\nEOF\n)\"", true),
        ("git commit -qam \"Don't crash\" && git push && gh pr create --title \"Don't crash\" --body \"Fixes it\"", true),
        ("gh pr view 12", false), ("gh pr list; echo pr create", false), ("gh pr create --fill && gh pr comment 45 --body x", false),
        ("gh pr comment 45 --body \"Rebase, then run gh pr create again\"", false), ("grep -rn 'gh pr create' docs; gh pr view 45 --comments", false), ("grep -rn 'gh pr create' docs", false),
    ]) func commandsThatMakeOne(command: String, isOne: Bool) { #expect(PullRequestAddress.isCreated(by: command) == isOne) }

    // MARK: Branches

    @Test func aBranchIsItsOwnOnlyIfItWasBegunThere() async throws {
        let box = try await GitSandbox().makeShop(), before = Date.now.addingTimeInterval(-60), folder = box.root + "/work"
        func own(since date: Date? = nil) async -> String? { await box.worker.ownBranch(at: folder, since: date ?? before) }
        // Someone else's, that is on the remote.
        try await box.git("push", "-q", "origin", "main:fix-the-cart")
        try await box.git("fetch", "-q", "origin")
        try await box.git("worktree", "add", "-q", "-b", "redcar/one", folder, "origin/main")
        #expect(await own() == "redcar/one")
        try await box.git("switch", "-q", "fix-the-cart", in: folder)
        #expect(await own() == nil)
        try await box.git("fetch", "-q", "origin", "fix-the-cart:looked-at", in: folder)
        try await box.git("switch", "-q", "looked-at", in: folder)
        #expect(await own() == nil)
        try await box.git("switch", "-q", "--detach", in: folder)
        #expect(await own() == nil)
        // The same in other ways.
        try box.write("theirs", to: "theirs.txt")
        try await box.commitAll("Theirs")
        try await box.git("push", "-q", "origin", "HEAD:theirs")
        try await box.git("reset", "-q", "--hard", "HEAD~1")
        try await box.git("fetch", "-q", "origin", "theirs", in: folder)
        try await box.git("switch", "-q", "-c", "theirs", "FETCH_HEAD", in: folder)
        #expect(await own() == nil)
        try await box.git("switch", "-q", "--detach", "origin/main", in: folder)
        try await box.git("branch", "-q", "-D", "theirs", in: folder)
        try await box.git("switch", "-q", "-c", "theirs", in: folder)
        #expect(await own() == "theirs")
        try await box.git("reset", "-q", "--hard", "origin/theirs", in: folder)
        #expect(await own() == nil)
        // Begun by a person in the project itself, and only looked at here.
        // Git's clock has whole seconds, and nothing may happen in both at the same time.
        try await Task.sleep(for: .seconds(2.1))
        try await box.git("switch", "-q", "-c", "by-hand")
        try await box.git("switch", "-q", "main")
        try await Task.sleep(for: .seconds(2.1))
        try await box.git("switch", "-q", "by-hand", in: folder)
        #expect(await own() == nil)
        // Its own, also under another name and after it was pushed.
        try await box.git("switch", "-q", "redcar/one", in: folder)
        try await box.git("switch", "-q", "-c", "faster-cart", in: folder)
        #expect(await own() == "faster-cart")
        try await box.git("push", "-q", "-u", "origin", "faster-cart", in: folder)
        try await box.git("branch", "-q", "-m", "fast-cart", in: folder)
        #expect(await own() == "fast-cart")
        // Begun when something was committed already, from another branch than the default one, or brought up to date first.
        try await box.git("commit", "-q", "--allow-empty", "-m", "Mine", in: folder)
        try await box.git("switch", "-q", "-c", "named-later", in: folder)
        #expect(await own() == "named-later")
        try await box.git("push", "-q", "origin", "origin/theirs:refs/heads/develop")
        try await box.git("fetch", "-q", "origin")
        try await box.git("switch", "-q", "-c", "from-develop", "origin/develop", in: folder)
        #expect(await own() == "from-develop")
        try await box.git("switch", "-q", "-c", "up-to-date", "origin/main", in: folder)
        try box.write("more", to: "more.txt")
        try await box.commitAll("More")
        try await box.git("push", "-q", "origin", "main")
        try await box.git("pull", "-q", in: folder)
        #expect(await own() == "up-to-date")
        // There before the agent was.
        #expect(await own(since: .now.addingTimeInterval(60)) == nil)
    }
}
#endif
