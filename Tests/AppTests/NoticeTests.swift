@testable import Redcar
import Foundation
import ImageIO
import RedcarModel
import Testing

private let hostID = UUID()
private func state(_ agents: [Agent] = [], triggers: [TriggerStatus] = [], recent: [Activity] = [], summaries: [MorningSummary] = []) -> HostState {
    HostState(host: HostInfo(id: hostID, name: "Studio", appVersion: "1.0"), agents: agents, triggers: triggers, recent: recent, summaries: summaries)
}
private func agent(_ state: Agent.State, request: Agent.Request? = nil, id: UUID = UUID(), unread: Bool = false, outcome: String? = nil) -> Agent {
    Agent(id: id, title: "Fix the cart", reason: .person(device: nil), state: state, activity: "Reading", request: request, outcome: outcome, projectPath: "/tmp/p", isUnread: unread)
}
private let question = Agent.Question(text: "Which one?", options: [.init(label: "Red"), .init(label: "Blue")])

@Suite struct NoticePlannerTests {
    private func plan(_ planner: inout NoticePlanner, _ state: HostState, onScreen: Bool = false) -> NoticePlanner.News {
        planner.update(state, hostLabel: nil) { _ in onScreen }
    }

    @Test func whatWasAlreadyThereIsNotNews() {
        var planner = NoticePlanner()
        #expect(plan(&planner, state([agent(.waiting), agent(.finished, unread: true)])).notices.isEmpty)
    }

    @Test(arguments: [Agent.State.waiting, .finished, .failed]) func eachChangeIsToldOnce(to end: Agent.State) {
        var planner = NoticePlanner(), one = agent(.working)
        _ = plan(&planner, state([one]))
        one.state = end
        #expect(plan(&planner, state([one])).notices.count == 1)
        one.title = "Renamed"; one.updatedAt = .distantFuture
        #expect(plan(&planner, state([one])).notices.isEmpty)
    }

    @Test(arguments: [Agent.State.working, .queued, .stopped]) func otherStatesAreQuiet(state end: Agent.State) {
        var planner = NoticePlanner(), one = agent(.waiting)
        _ = plan(&planner, state([one]))
        one.state = end
        let news = plan(&planner, state([one]))
        #expect(news.notices.isEmpty)
        #expect(news.settled == [NoticePlanner.id(one.id)])
    }

    @Test func aSecondQuestionIsNews() {
        var planner = NoticePlanner(), one = agent(.waiting, request: .init(id: "1", kind: .message("A?")))
        _ = plan(&planner, state([one]))
        one.request = .init(id: "2", kind: .message("B?"))
        #expect(plan(&planner, state([one])).notices.map(\.body) == ["B?"])
    }

    /// It starts no agent, so nothing else would say so.
    @Test func whatATriggerLeavesToThePersonIsNews() {
        let trigger = Trigger(name: "Fix checks", isOn: true, when: .github(query: "is:pr"), then: .startAgent(AgentPlan(prompt: "x", projectPath: "", goesToAuthor: true)))
        let stopped = agent(.stopped), triggers = [TriggerStatus(trigger: trigger)]
        func fired(needsYou: Bool?) -> Activity { Activity(kind: .fired, text: "Left to you", agentID: stopped.id, triggerID: trigger.id, needsYou: needsYou) }
        var planner = NoticePlanner()
        _ = plan(&planner, state([stopped], triggers: triggers))
        #expect(plan(&planner, state([stopped], triggers: triggers, recent: [fired(needsYou: nil)])).notices.isEmpty)
        let news = plan(&planner, state([stopped], triggers: triggers, recent: [fired(needsYou: true)]))
        #expect(news.notices.map(\.title) == ["Fix checks"] && news.notices.first?.body == "Left to you" && news.notices.first?.link.agent == stopped.id)
    }

    @Test func theAgentOnScreenIsQuiet() {
        var planner = NoticePlanner(), one = agent(.working)
        _ = plan(&planner, state([one]))
        one.state = .finished
        #expect(plan(&planner, state([one]), onScreen: true).notices.isEmpty)
        #expect(plan(&planner, state([one])).notices.isEmpty)
    }

    @Test func aNewAgentThatAsksFirstIsNews() {
        var planner = NoticePlanner()
        _ = plan(&planner, state())
        let notice = plan(&planner, state([agent(.waiting, request: .init(id: "1", kind: .start(prompt: "Review it")))])).notices.first
        #expect(notice?.takesReply == false)
        #expect(notice?.link.options == [])
        #expect(notice?.body.contains("Review it") == true)
    }

    @Test func readingOrRemovingTakesTheNoticeAway() {
        var planner = NoticePlanner()
        let a = agent(.finished, unread: true), b = agent(.failed, unread: true)
        _ = plan(&planner, state([a, b]))
        var read = a; read.isUnread = false
        #expect(Set(plan(&planner, state([read])).settled) == [NoticePlanner.id(a.id), NoticePlanner.id(b.id)])
        #expect(plan(&planner, state([read])).settled.isEmpty)
    }

    @Test func aPermissionShowsAllOfItAndHasNoButtons() throws {
        let command = "rm -rf build && " + String(repeating: "x", count: 500)
        let notice = try #require(NoticePlanner.notice(for: agent(.waiting, request: .init(id: "1", kind: .permission(.init(tool: "Bash", detail: command, alwaysRule: "Bash(rm *)")))), host: hostID, hostLabel: nil))
        #expect(notice.body.contains(command))
        #expect(notice.link.options.isEmpty && !notice.takesReply)
    }

    @Test func onlyOneSimpleQuestionHasButtons() throws {
        func notice(_ kind: Agent.Request.Kind) throws -> Notice { try #require(NoticePlanner.notice(for: agent(.waiting, request: .init(id: "1", kind: kind)), host: hostID, hostLabel: "Studio")) }
        let one = try notice(.questions([question]))
        #expect(one.link.options == ["Red", "Blue"] && one.takesReply && one.link.question == "Which one?")
        #expect(one.subtitle == "Waiting for you on Studio")
        var several = question; several.allowsSeveral = true
        #expect(try notice(.questions([several])).link.options.isEmpty)
        #expect(try !notice(.questions([question, .init(text: "And?", options: [])])).takesReply)
        #expect(try !notice(.plan("Do it")).takesReply)
    }

    @Test func whatIsMissingAndMarkdownAreSaidInPlainWords() throws {
        func words(_ request: Agent.Request.Kind, activity: String) throws -> (row: String, notice: String) {
            var one = agent(.waiting, request: .init(id: "1", kind: request))
            one.activity = activity
            return (AgentRowWords.activity(one), try #require(NoticePlanner.notice(for: one, host: hostID, hostLabel: nil)).body)
        }
        #expect(try words(.start(prompt: "Review it"), activity: "Wants to start") == ("Wants to start", "Wants to start. Review it"))
        #expect(try words(.message("**What next?** I could:\n- fix `a`\n- stop"), activity: "What next?** I could") == ("What next? I could: • fix a • stop", "What next? I could: • fix a • stop"))
    }

    @Test func summariesAndTellMeTriggers() {
        var planner = NoticePlanner()
        let tell = TriggerStatus(trigger: Trigger(name: "Checks failed", when: .github(query: "x"), then: .notify(text: "t")))
        let other = TriggerStatus(trigger: Trigger(name: "Other", when: .github(query: "x"), then: .morningSummary))
        var summary = MorningSummary(since: .now, state: .writing, headline: "Two things")
        _ = plan(&planner, state(triggers: [tell, other], summaries: [summary]))
        summary.state = .ready
        let recent = [Activity(kind: .fired, text: "Checks failed on A", triggerID: tell.id), Activity(kind: .fired, text: "no", triggerID: other.id)]
        let full = state(triggers: [tell, other], recent: recent, summaries: [summary])
        #expect(plan(&planner, full).notices.map(\.body) == ["Two things", "Checks failed on A"])
        #expect(plan(&planner, full).notices.isEmpty)
    }
}

@MainActor private final class FakeCenter: NoticePosting {
    var asked = 0, posted: [Notice] = [], withdrawn: [String] = [], badge = 0
    func askPermission() async { asked += 1 }
    func post(_ notice: Notice) { posted.append(notice) }
    func withdraw(_ ids: [String]) { withdrawn += ids }
    func setBadge(_ count: Int) { badge = count }
}

/// Changes on demand and records what it is told to do.
private actor FakeHost: HostClient {
    private var continuation: AsyncStream<HostUpdate>.Continuation?
    private(set) var commands: [HostCommand] = []
    private let start: HostState
    var fails = false
    init(_ start: HostState) { self.start = start }
    func updates() -> AsyncStream<HostUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: HostUpdate.self)
        continuation.yield(.state(start)); self.continuation = continuation
        return stream
    }
    func send(_ update: HostUpdate) { continuation?.yield(update) }
    func fail() { fails = true }
    func perform(_ command: HostCommand) async throws -> HostResult {
        if fails { throw HostError("That question was already answered.") }
        commands.append(command); return .done
    }
}

@MainActor private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<200 { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return false
}

@Suite @MainActor struct NotifierTests {
    @Test func answeringFromANotificationTakesUnlocking() throws {
        let asking = agent(.waiting, request: .init(id: "q", kind: .questions([question])))
        let notice = try #require(NoticePlanner.notice(for: asking, host: hostID, hostLabel: nil))
        let actions = try #require(SystemNotices.category(for: notice)).actions
        #expect(actions.map(\.title) == ["Red", "Blue", "Reply"])
        #expect(actions.allSatisfy { $0.options.contains(.authenticationRequired) })
    }

    @Test func watchesHostsAndRespectsWhatIsOnScreen() async {
        var a = agent(.working), b = agent(.working)
        let client = FakeHost(state([a, b])), center = FakeCenter(), model = AppModel()
        let notifier = Notifier(model: model, center: center, isLooking: { true })
        notifier.start()
        model.add(HostModel(info: HostInfo(id: hostID, name: "Studio", appVersion: "1"), isLocal: true, client: client))
        #expect(await eventually { center.asked == 1 })
        model.open(a.id, on: hostID)
        a.state = .finished
        await client.send(.agent(a))
        b.state = .waiting; b.request = .init(id: "q", kind: .questions([question]))
        await client.send(.agent(b))
        #expect(await eventually { center.badge == 1 && !center.posted.isEmpty })
        #expect(center.posted.map(\.link.agent) == [b.id])
        #expect(center.asked == 1)
        notifier.stop()
    }

    @Test func answersGoToTheRequestTheyWereFor() async throws {
        let asking = agent(.waiting, request: .init(id: "q", kind: .questions([question])))
        let client = FakeHost(state([asking])), center = FakeCenter(), model = AppModel()
        let notifier = Notifier(model: model, center: center, isLooking: { false })
        model.add(HostModel(info: HostInfo(id: hostID, name: "Studio", appVersion: "1"), isLocal: true, client: client))
        let link = try #require(NoticePlanner.notice(for: asking, host: hostID, hostLabel: nil)).link
        // The host is still connecting here, as it is when a notification starts the app.
        await notifier.respond(.option(1), to: link)
        await notifier.respond(.text(" Green "), to: link)
        #expect(await client.commands == [.reply(asking.id, .answers(["Which one?": ["Blue"]]), requestID: "q"), .reply(asking.id, .answers(["Which one?": ["Green"]]), requestID: "q")])
        await client.fail()
        await notifier.respond(.option(0), to: link)
        #expect(center.posted.map(\.title) == ["Your answer wasn’t sent"])
        #expect(center.posted.first?.body == "That question was already answered.")
    }

    @Test func anAnswerThatMayHaveArrivedIsNotCalledUnsent() async throws {
        let asking = agent(.waiting, request: .init(id: "q", kind: .questions([question]))), gate = Gate(), refusal = HostError("That question was already answered.")
        let client = ScriptedHost([asking]) { command in
            guard case .reply = command else { return nil }
            throw UnconfirmedError("Lost.") { await gate.wait(); throw refusal }
        }
        let center = FakeCenter(), model = AppModel(), notifier = Notifier(model: model, center: center, isLooking: { false })
        model.add(HostModel(info: client.info, isLocal: true, client: client))
        let link = try #require(NoticePlanner.notice(for: asking, host: client.info.id, hostLabel: nil)).link
        await notifier.respond(.text("Green"), to: link)
        #expect(center.posted.map(\.title) == ["Not known yet whether your answer arrived"])
        let message = model.hosts[0].message(to: asking.id)
        #expect(await eventually { message.unconfirmed.map(\.draft.text) == ["Green"] })
        await gate.open()
        #expect(await eventually { center.posted.count == 2 })
        #expect(center.posted.last?.title == "Your answer wasn’t sent" && center.posted.last?.body == refusal.message)
        #expect(message.draft.text == "Green")
    }

    @Test func clickingOpensTheAgent() async {
        let model = AppModel(), one = UUID()
        let notifier = Notifier(model: model, center: FakeCenter(), isLooking: { false })
        var shown = 0
        notifier.showWindow = { shown += 1 }
        await notifier.respond(.open, to: .init(place: .agent, host: hostID, agent: one))
        #expect(model.screen == .agents && model.selectedAgent == .init(host: hostID, agent: one) && shown == 1)
        await notifier.respond(.option(9), to: .init(place: .morning, host: hostID))
        #expect(model.screen == .morning)
        var pages: [URL] = []
        notifier.openPage = { pages.append($0) }
        let pull = URL(string: "https://github.com/example/shop/pull/7")!
        await notifier.respond(.open, to: .init(place: .triggers, host: hostID, url: pull))
        await notifier.respond(.open, to: .init(place: .triggers, host: hostID, url: URL(string: "file:///tmp/run.command")!))
        #expect(pages == [pull] && model.screen == .triggers)
    }
}

@Suite @MainActor struct WordsTests {
    @Test func headline() {
        #expect(OverviewWords.headline([DemoHost.sampleState()]) == "2 agents working, 3 waiting for you, 1 finished since you last looked, watching 4 triggers")
        #expect(OverviewWords.headline([state([agent(.waiting)])]) == "1 agent waiting for you, no triggers on")
        #expect(OverviewWords.headline([state()]) == "No agents working, no triggers on")
        let unseen = [agent(.failed, unread: true), agent(.finished, unread: true), agent(.finished, unread: true), agent(.failed)]
        #expect(OverviewWords.headline([state(unseen)]) == "1 agent failed, 2 finished since you last looked, no triggers on")
    }

    @Test func firstStepsNeverHideAnAgent() async {
        func startsWith(_ agents: [Agent]) async -> Bool? {
            let host = HostModel(info: HostInfo(id: hostID, name: "Studio", appVersion: "1"), isLocal: true, client: FakeHost(state(agents)))
            host.start()
            defer { host.stop() }
            return await eventually { host.connection == .connected } ? host.needsGettingStarted : nil
        }
        #expect(await startsWith([]) == true)
        #expect(await startsWith([agent(.waiting)]) == false)
    }

    @Test func ages() {
        let now = Date.now
        #expect([10, 60, 3_599, 3_600, 86_400 * 3].map { AgeText.short(from: now.addingTimeInterval(-$0), to: now) } == ["now", "1m", "59m", "1h", "3d"])
        #expect(AgeText.short(from: now.addingTimeInterval(60), to: now) == "now")
        #expect(TimeWords.ago(now.addingTimeInterval(-120), now: now) == "2 minutes ago")
    }
}

@Suite @MainActor struct ListTests {
    private func demo() async -> AppModel {
        let model = AppModel()
        model.add(HostModel(info: DemoHost.sampleState().host, isLocal: true, client: DemoHost()))
        _ = await eventually { model.waitingCount == 3 }
        return model
    }

    @Test func agentsAreGroupedInOrderAndOldOnesCollapse() async {
        let model = await demo()
        #expect(AgentGroups(model, search: "").current.map(\.state) == [.waiting, .working, .finished, .failed])
        let later = AgentGroups(model, search: "", now: .now.addingTimeInterval(200_000))
        #expect(later.current.map(\.state) == [.waiting, .working, .finished], "unread ones stay")
        #expect(later.earlier.map(\.agent.state) == [.failed])
        #expect(AgentGroups(model, search: "148 cart").current.flatMap(\.agents).map(\.agent.id) == [DemoHost.ticketAgent])
        #expect(AgentGroups(model, search: "zzz").isEmpty)
    }

    @Test func paletteFindsThings() async {
        let model = await demo()
        let items = PaletteItem.all(in: model)
        #expect(Set(items.map(\.id)).count == items.count)
        #expect(PaletteItem.matching("new ag", in: items).first?.id == "new")
        #expect(PaletteItem.matching("standup", in: items).first?.title == "Write Morning Summary Now")
        #expect(PaletteItem.matching("trig", in: items).first?.id == "screen-triggers")
        #expect(PaletteItem.matching("redcar/shop-148", in: items).first?.title.hasPrefix("SHOP-148") == true)
        #expect(PaletteItem.matching("qqq", in: items).isEmpty)
        let trigger = DemoHost.sampleState().triggers[0]
        let found = PaletteItem.matching(trigger.trigger.name, in: items).first
        guard case .showTrigger(let ref)? = found?.action else { Issue.record("A trigger only opens \(String(describing: found))"); return }
        #expect(ref == .init(host: DemoHost.sampleState().host.id, trigger: trigger.id))
        #expect(PaletteItem.matching("  ", in: items).map(\.id) == items.map(\.id))
    }
}

@Suite struct ImageTests {
    @Test func junkIsRefusedAndPicturesShrink() async throws {
        #expect(await ComposerImage.prepare(Data([1, 2, 3])) == nil)
        #expect(await ComposerImage.prepare(Data()) == nil)
        let context = try #require(CGContext(data: nil, width: 4000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let big = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, big, nil); CGImageDestinationFinalize(destination)
        let picked = try #require(await ComposerImage.prepare(data as Data))
        let source = try #require(CGImageSourceCreateWithData(picked as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == ComposerImage.longestSide)
        #expect(picked.starts(with: [0x89, 0x50]))
    }
}

@Suite struct NewAgentChoicesTests {
    @Test func onlyThePlaceIsRemembered() throws {
        let last = NewAgentChoices(host: hostID, projectPath: "/p", model: "opus", effort: .max, permissionMode: .plan, usesWorktree: false)
        let saved = try JSONDecoder().decode(NewAgentChoices.self, from: JSONEncoder().encode(last))
        #expect(saved == NewAgentChoices(host: hostID, projectPath: "/p"))
    }

    @Test func settingsAreFollowedUntilSomethingIsChosen() {
        let old = HostSettings(defaultModel: "opus"), new = HostSettings(defaultModel: "sonnet", defaultPermissionMode: .manual)
        var choices = NewAgentChoices(projectPath: "/p")
        choices.take(old)
        var chosen = choices
        chosen.permissionMode = .plan
        choices.follow(new, insteadOf: old)
        #expect(choices == NewAgentChoices(projectPath: "/p", model: "sonnet", permissionMode: .manual))
        let before = chosen
        chosen.follow(new, insteadOf: old)
        #expect(chosen == before)
    }
}
