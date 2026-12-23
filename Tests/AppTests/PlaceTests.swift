@testable import Redcar
import AppKit
import RedcarModel
import SwiftUI
import Testing

private let shop = Place.folder("/tmp/shop"), tools = Place.repository("acme/tools")

private func placeAgent(_ kind: Agent.Request.Kind? = nil, state: Agent.State = .waiting, path: String = "") -> Agent {
    Agent(title: "SHOP-153 Print gift receipts", reason: .person(device: nil), state: state, activity: "Finding its project", request: kind.map { .init(id: "place", kind: $0) }, projectPath: path)
}
private func question(_ places: Place...) -> Agent.Request.Kind {
    .place(.init(prompt: "Print it", why: "The ticket doesn’t say.", suggestions: places.map { .init($0) }))
}

@Suite struct PlaceWordsTests {
    @Test func theButtonSaysWhatItDoes() {
        #expect([shop, tools, nil].map(PlaceWords.start) == ["Start in shop", "Clone and Start", "Start"])
    }

    @Test func aCloneIsAlwaysAnnounced() {
        func detail(_ place: Place, _ detail: String = "") -> String { PlaceWords.detail(.init(place, detail: detail), here: "Studio") }
        #expect(detail(shop) == "" && detail(shop, "You chose it before") == "You chose it before")
        #expect(detail(tools) == "Not on Studio yet, so it’s cloned first")
        #expect(detail(tools, "Prints labels") == "Prints labels. Not on Studio yet, so it’s cloned first")
        #expect(detail(tools, "Clones it again") == "Clones it again")
    }

    @Test func aTryOutSaysWhereEachWouldWork() {
        func words(_ place: Place?, _ then: Trigger.Action = .startAgent(AgentPlan(prompt: "Do it", projectPath: ""))) -> String? {
            PlaceWords.place(of: .init(id: "1", title: "Cart", place: place), for: Trigger(name: "", when: .jira(query: "x"), then: then))
        }
        #expect([shop, tools, nil].map { words($0) } == ["In shop", "Would clone acme/tools", "Claude chooses the project when it fires"])
        #expect(words(nil, .notify(text: "t")) == nil)
        // The trigger says it already.
        #expect(words(shop, .startAgent(AgentPlan(prompt: "Do it", projectPath: "/tmp/shop"))) == nil)
    }

    @Test func startingOverSaysWhatBecomesOfBoth() {
        for (place, start) in [(shop, "A new agent starts in shop"), (tools, "Redcar clones acme/tools")] {
            #expect(PlaceWords.startingOver(in: place).hasPrefix(start) && PlaceWords.startingOver(in: place).contains("This one is stopped and kept"))
        }
    }

    @Test(arguments: ConditionParts.Kind.allCases) func onlyAFolderNeedsNoNote(kind: ConditionParts.Kind) {
        func note(_ path: String) -> String? { PlaceWords.note(on: AgentPlan(prompt: "", projectPath: path), kind, here: "Studio") }
        #expect(note("") != nil && note("acme/tools")?.contains("Studio") == true && note("/tmp/shop") == nil)
    }
}

@Suite struct AgentWithoutAProjectTests {
    /// Neither an empty name nor something that needs a folder.
    @Test(arguments: ["", "acme/tools"]) func nothingIsMadeUp(path: String) {
        let agent = placeAgent(state: .queued, path: path)
        #expect(agent.folder == nil && !agent.hasOwnWorktree && agent.isGettingItsProject)
        #expect(AgentRowWords.place(agent, hostLabel: nil) == (path.isEmpty ? nil : path))
        #expect(AgentRowWords.place(agent, hostLabel: "Studio") == (path.isEmpty ? "On Studio" : "acme/tools on Studio"))
        #expect(AgentRowWords.activity(agent) == "Finding its project")
        // Found, but its worktree isn't made yet.
        var found = agent
        found.projectPath = "/tmp/shop"
        #expect(found.folder == nil && !found.hasOwnWorktree)
        found.workingPath = "/tmp/shop"
        #expect(found.folder == "/tmp/shop" && !found.isGettingItsProject)
    }

    @Test func onlyWhatRedcarChoseCanBeStartedOver() {
        var agent = placeAgent(state: .working, path: "/tmp/shop")
        #expect(!agent.canStartOver)
        agent.projectReason = "It’s about the shop."
        #expect(agent.canStartOver)
    }

    @Test func theNoticeAsksAndOpensTheCard() throws {
        let agent = placeAgent(question(shop)), host = UUID()
        let notice = try #require(NoticePlanner.notice(for: agent, host: host, hostLabel: nil))
        #expect(notice.body == "Which project should this be in? The ticket doesn’t say.")
        #expect(notice.link == .init(place: .agent, host: host, agent: agent.id, request: "place") && !notice.takesReply)
    }
}

@Suite struct ProjectChoicesTests {
    private let projects = [Project(path: "/tmp/site", isGitRepository: true, lastUsed: .distantPast), Project(path: "/tmp/shop", isGitRepository: true, lastUsed: .now)]
    private func choices(_ query: String) -> [String] {
        ProjectChoices(query, projects: projects, repositories: [Repository(name: "acme/tools", about: "Prints labels"), Repository(name: "acme/shop-app")]).all.map(\.place.text)
    }

    @Test func theOneUsedLastIsFirst() { #expect(choices("") == ["/tmp/shop", "/tmp/site", "acme/tools", "acme/shop-app"]) }

    @Test func everyWordHasToFit() {
        #expect(choices("SHOP") == ["/tmp/shop", "acme/shop-app"])
        #expect(choices("acme labels") == ["acme/tools"] && choices("nothing").isEmpty)
    }

    @Test func whatIsTypedInFullCanBeChosen() {
        #expect(choices("sam/recipes") == ["sam/recipes"] && choices("/tmp/other") == ["/tmp/other"])
        #expect(choices("Acme/Tools") == ["acme/tools"], "it is listed already")
    }

    @Test(arguments: ["https://github.com/acme/tools", "https://github.com/acme/tools.git", "git@github.com:acme/tools.git", "github.com/acme/tools/pull/3", " https://www.github.com/acme/tools?tab=readme ", "ssh://git@github.com/acme/tools"])
    func anAddressIsARepository(address: String) { #expect(ProjectChoices.place(in: address) == tools) }

    @Test(arguments: ["https://example.com/acme/tools", "https://github.com/acme", "https://github.com/acme/..", "acme", "acme/tools/more"])
    func anythingElseIsNot(text: String) { #expect(ProjectChoices.place(in: text) == nil) }
}

@MainActor @Suite(.serialized) struct PlaceCardTests {
    /// The card with the choices above each other, and the button that starts at the bottom left.
    private func card(_ agent: Agent, _ client: ScriptedHost) async -> TestWindow {
        let window = TestWindow(client, size: .init(width: 600, height: 500)) { CardHarness(host: $0, id: agent.id) }
        await eventually { window.host.agent(agent.id) != nil }
        await window.settle(0.5)
        return window
    }

    private func click(_ ys: StrideTo<CGFloat>, in window: TestWindow, until isDone: () async -> Bool) async {
        for y in ys where await !isDone() {
            window.click(.init(x: 30, y: y))
            await window.settle(0.1)
        }
    }

    private func start(_ window: TestWindow, _ client: ScriptedHost) async -> [Reply] {
        await click(stride(from: 5, to: 495, by: 10), in: window) { await !replies(client).isEmpty }
        return await replies(client)
    }

    private func replies(_ client: ScriptedHost) async -> [Reply] { await client.commands.compactMap { if case .reply(_, let reply, _) = $0 { reply } else { nil } } }

    @Test func aChosenSuggestionIsSent() async throws {
        let agent = placeAgent(question(shop, tools)), client = ScriptedHost([agent]), window = await card(agent, client)
        defer { window.close() }
        let answer = window.host.answer(to: try #require(agent.request), of: agent.id)
        await click(stride(from: 495, to: 5, by: -10), in: window) { answer.place == tools }
        #expect(answer.place == tools)
        #expect(await start(window, client) == [.start(in: tools)])
        await eventually { answer.place == nil }
        #expect(answer.place == nil)
    }

    /// With several, Redcar chooses for nobody. With one it is a matter of yes or no.
    @Test(arguments: [(question(tools), [Reply.start(in: tools)]), (question(shop, tools), [])]) func onlyASingleSuggestionIsChosenAlready(kind: Agent.Request.Kind, sent: [Reply]) async {
        let agent = placeAgent(kind), client = ScriptedHost([agent]), window = await card(agent, client)
        defer { window.close() }
        // As far up as the buttons go.
        await click(stride(from: 5, to: 170, by: 10), in: window) { await !replies(client).isEmpty }
        #expect(await replies(client) == sent)
    }

    @Test(arguments: [nil, shop, tools] as [Place?]) func aStartGoesWhereSomeoneChose(place: Place?) async throws {
        let agent = placeAgent(.start(prompt: "Print it"), path: "/tmp/shop"), client = ScriptedHost([agent]), window = await card(agent, client)
        defer { window.close() }
        window.host.answer(to: try #require(agent.request), of: agent.id).place = place
        await window.settle(0.3)
        #expect(await start(window, client) == [place == tools ? .start(in: tools) : .allow])
    }

    @Test func anAgentWithoutAProjectOffersNothingThatNeedsOne() async {
        let agent = placeAgent(question(shop)), window = TestWindow(ScriptedHost([agent, testAgent()])) { AgentDetail(host: $0, agentID: agent.id) }
        defer { window.close() }
        await eventually { window.host.agent(agent.id) != nil }
        await window.settle(0.5)
        #expect(window.views(ComposerTextView.TextView.self).isEmpty, "nobody would read a message")
        #expect(window.views(NSSegmentedControl.self).isEmpty, "there are no changes")
    }

    @Test func aFolderIsListedUnderThePathTheMacSettlesOn() async throws {
        let client = ScriptedHost(), host = await connected(client)
        await client.change { [client] command in
            guard case .addProject = command else { return nil }
            await client.send(.projects([Project(path: "/tmp/shop", isGitRepository: true), Project(path: "/tmp/tools", isGitRepository: true)]))
            // The news and the answer come separately.
            try? await Task.sleep(for: .milliseconds(100))
            return .done
        }
        #expect(try await host.addProject("/tmp/tools/Sources/") == "/tmp/tools")
        #expect(try await host.addProject("/tmp/shop") == "/tmp/shop")
    }
}

private struct CardHarness: View {
    let host: HostModel
    let id: Agent.ID
    var body: some View { if let agent = host.agent(id) { RequestCard(host: host, agent: agent) } }
}
