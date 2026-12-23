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
        #expect([shop, tools, nil].map { PlaceWords.start(in: $0, isMissing: true) } == ["Start in shop", "Clone and Start", "Start"])
        // Chosen by someone who can't know whether it is there.
        #expect([shop, tools].map { PlaceWords.start(in: $0, isMissing: false) } == ["Start in shop", "Start in acme/tools"])
    }

    @Test func aCloneIsAlwaysAnnounced() {
        func detail(_ place: Place, _ detail: String = "") -> String { PlaceWords.detail(.init(place, detail: detail), here: "Studio") }
        #expect(detail(shop) == "" && detail(shop, "You chose it before") == "You chose it before")
        #expect(detail(tools) == "Not on Studio yet, so it’s cloned first")
        #expect(detail(tools, "Prints labels") == "Prints labels. Not on Studio yet, so it’s cloned first")
        #expect(detail(tools, "It prints labels.") == "It prints labels. Not on Studio yet, so it’s cloned first")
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
        for (place, start) in [(shop, "A new agent starts in shop with the same task. This"), (tools, "A new agent starts in acme/tools with the same task. Redcar clones it first, if it isn’t on Studio. This")] {
            let words = PlaceWords.startingOver(in: place, here: "Studio")
            #expect(words.hasPrefix(start) && words.contains("This one is stopped and kept"))
        }
    }

    @Test(arguments: ConditionParts.Kind.allCases) func onlyAFolderNeedsNoNote(kind: ConditionParts.Kind) {
        func note(_ path: String) -> String? { PlaceWords.note(on: AgentPlan(prompt: "", projectPath: path), kind, here: "Studio") }
        // Such a trigger isn't about anything new each time.
        #expect(note("")?.contains("stays with what you answer") == (kind == .schedule))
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

    @Test(arguments: ["/tmp/shop", "acme/tools"]) func whatSomeoneHadToChooseCanBeStartedOver(path: String) {
        for state in [Agent.State.working, .queued, .stopped] {
            var agent = placeAgent(state: state, path: path)
            #expect(!agent.canStartOver)
            agent.projectReason = "It’s about the shop."
            #expect(agent.canStartOver)
        }
        // The card has a button for it.
        var asking = placeAgent(question(tools), path: path)
        asking.projectReason = "It’s about the shop."
        #expect(!asking.canStartOver)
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

    @Test func clonesOnTheMacFollowTheProjects() {
        let choices = ProjectChoices("", projects: projects, folders: ["/tmp/shop", "/tmp/recipes"], repositories: [])
        #expect(choices.projects.map(\.place.text) == ["/tmp/shop", "/tmp/site", "/tmp/recipes"] && choices.repositories.isEmpty)
        #expect(ProjectChoices("recipes", projects: projects, folders: ["/tmp/recipes"], repositories: []).all.map(\.place.text) == ["/tmp/recipes"])
    }

    @Test func everyWordHasToFit() {
        #expect(choices("SHOP") == ["/tmp/shop", "acme/shop-app"])
        #expect(choices("acme labels") == ["acme/tools"] && choices("nothing").isEmpty)
    }

    @Test func theArrowsStopAtTheEnds() {
        let choices = ProjectChoices("", projects: projects, repositories: [Repository(name: "acme/tools")])
        #expect(choices.step(1, from: nil) == shop && choices.step(-1, from: nil) == tools)
        #expect(choices.step(1, from: .folder("/tmp/site")) == tools && choices.step(1, from: tools) == tools && choices.step(-1, from: shop) == shop)
        #expect(ProjectChoices("nothing", projects: projects, repositories: []).step(1, from: nil) == nil)
    }

    @Test func whatIsTypedInFullCanBeChosen() {
        #expect(choices("sam/recipes") == ["sam/recipes"] && choices("/tmp/other") == ["/tmp/other"])
        #expect(choices("Acme/Tools") == ["acme/tools"], "it is listed already")
    }

    /// Return takes it, so half a name must not count as all of one.
    @Test func whatIsListedComesBeforeWhatIsTyped() {
        func best(_ query: String, except: Place? = nil) -> String? {
            ProjectChoices(query, projects: projects, repositories: ["acme/toolbox", "acme/tools", "acme/tool"].map { Repository(name: $0) }, except: except).best?.text
        }
        #expect(best("acme/to") == "acme/toolbox" && best("/tmp/sh") == "/tmp/shop")
        #expect(best("Acme/Tool") == "acme/tool" && best("https://github.com/acme/tools") == "acme/tools", "typed in full")
        #expect(best("acme/recipes") == "acme/recipes" && best("nothing") == nil)
        #expect(best("", except: shop) == "/tmp/site" && best("box", except: .repository("acme/toolbox")) == nil)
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
        #expect(window.window.toolbar?.items.first?.itemIdentifier == .flexibleSpace, "the buttons are on the right, as with a project")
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
        // No agent has anything to do with it, so there is nothing to look for in Agents.
        await client.change { _ in throw UnconfirmedError("Lost.") { .done } }
        await #expect(throws: HostError("The connection to Studio was lost. Try again.")) { try await host.addProject("/tmp/tools") }
    }
}

@MainActor @Suite(.serialized) struct ProjectChooserTests {
    private func client(_ agents: [Agent] = [], fails: Bool = false, started: UUID = UUID()) -> ScriptedHost {
        ScriptedHost(agents) { command in
            switch command {
            case .loadFolders: .folders(["/tmp/recipes"])
            case .loadRepositories: .repositories([Repository(name: "acme/tools"), Repository(name: "acme/toolbox")])
            case .startOver: if fails { throw HostError("No such repository.") } else { .agent(started) }
            default: nil
            }
        }
    }

    /// Types into the field at the top.
    private func editor(in window: NSWindow) async throws -> NSTextView {
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        func field() -> NSTextField? { window.contentView.map(fields)?.first { $0.isEditable && $0.placeholderString?.hasPrefix("Search, or type") == true } }
        await eventually { field() != nil }
        let found = try #require(field())
        window.makeFirstResponder(found)
        return try #require(found.currentEditor() as? NSTextView)
    }

    private func write(_ text: String, in editor: NSTextView, of window: TestWindow, thenReturn: Bool = true) async {
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle(0.4)
        // On a busy Mac the list may not show yet what fits.
        await window.rest { window.views(NSTableView.self).map(\.numberOfRows) }
        if thenReturn { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    }

    /// Whoever closes it while nobody knows yet hears of it later.
    @Test(arguments: [false, true]) func whatGoesWrongAfterClosingIsSaid(isRefused: Bool) async throws {
        let gate = Gate(), window = TestWindow(client()) { host in
            SheetHarness {
                ProjectChooser(host: host, confirm: "Start Over") { _, isUnsure in
                    isUnsure()
                    await gate.wait()
                    if isRefused { throw HostError("There is no folder there.") } else { throw UnconfirmedError("Lost.") { .done } }
                }
            }
        }
        defer { window.close() }
        await eventually { window.window.attachedSheet != nil }
        let sheet = try #require(window.window.attachedSheet)
        await write("sam/recipes", in: try await editor(in: sheet), of: window)
        await window.settle(0.5)
        // “Close” is at the bottom, left of the button that is off.
        for x in stride(from: 480.0, to: 200, by: -20) where window.window.attachedSheet != nil {
            TestWindow.click(.init(x: x, y: 32), in: sheet)
            await window.settle(0.3)
        }
        #expect(window.window.attachedSheet == nil && window.host.problem == nil)
        await gate.open()
        await eventually { window.host.problem != nil }
        #expect(window.host.problem?.contains(isRefused ? "“Start Over” didn’t work. There is no folder there." : "nobody can tell whether “Start Over” worked") == true && window.host.isInDoubt == !isRefused)
    }

    @Test func afterAProblemTypingGoesOn() async throws {
        let window = TestWindow(client(), size: .init(width: 500, height: 540)) { ProjectChooser(host: $0) { _, _ in
            try await Task.sleep(for: .milliseconds(200))
            throw HostError("No such repository.")
        } }
        defer { window.close() }
        await write("sam/recipes", in: try await editor(in: window.window), of: window)
        await window.settle(0.8)
        #expect(window.window.firstResponder is NSTextView)
    }

    @Test func tryingAgainAsksForTheFoldersToo() async throws {
        let client = ScriptedHost { command in
            if [.loadFolders, .loadRepositories].contains(command) { throw HostError("Not connected.") }
            return nil
        }
        let window = TestWindow(client, size: .init(width: 500, height: 540)) { ProjectChooser(host: $0) { _, _ in } }
        defer { window.close() }
        await window.settle(1)
        await client.change { command in
            switch command {
            case .loadFolders: .folders(["/tmp/recipes"])
            case .loadRepositories: .repositories([Repository(name: "acme/tools")])
            default: nil
            }
        }
        // “Try Again” is somewhere on the right.
        for y in stride(from: 20.0, to: 500, by: 8) where await client.commands.count(where: { $0 == .loadRepositories }) == 1 {
            window.click(.init(x: 440, y: y))
            await window.settle(0.05)
        }
        #expect(await client.commands.count { $0 == .loadFolders } == 2)
    }

    /// Settings has a window of its own, so a Mac can be removed there while this is open.
    @Test func anotherMacHasOtherFolders() async throws {
        let first = client(), second = client(), window = TestWindow(first) { PickerHarness(host: $0) }
        defer { window.close() }
        window.model.add(HostModel(info: second.info, isLocal: false, client: second))
        // “Another Project…” is on the right.
        for y in stride(from: 690.0, to: 400, by: -8) where await !first.commands.contains(.loadFolders) {
            window.click(.init(x: 760, y: y))
            await window.settle(0.05)
        }
        let asked = await first.commands, others = await second.commands
        #expect(asked.contains(.loadFolders) && !others.contains(.loadFolders))
        window.model.remove(window.host.id)
        #expect(await eventually { Set([.loadFolders, .loadRepositories]).isSubset(of: await second.commands) })
    }

    @Test(arguments: [("acme/to", "acme/tools"), ("toolbox", "acme/toolbox"), ("sam/recipes", "sam/recipes"), ("recipes", "/tmp/recipes")]) func returnTakesTheFirstThatFits(typed: String, chosen: String) async throws {
        let client = client(), chosenPlaces = Chosen()
        let window = TestWindow(client, size: .init(width: 500, height: 540)) { ProjectChooser(host: $0) { place, _ in chosenPlaces.all.append(place) } }
        defer { window.close() }
        let editor = try await editor(in: window.window)
        await eventually { await client.answered.count { [.loadRepositories, .loadFolders].contains($0) } == 2 }
        await write(typed, in: editor, of: window)
        await eventually { !chosenPlaces.all.isEmpty }
        #expect(chosenPlaces.all.map(\.text) == [chosen])
    }

    /// GitHub takes its time, and nobody waits for it before typing.
    @Test(arguments: [("acme/to", "acme/tools"), ("toolbox", "acme/toolbox")]) func returnTakesWhatArrivedAfterTyping(typed: String, chosen: String) async throws {
        let gate = Gate(), chosenPlaces = Chosen(), client = ScriptedHost { command in
            guard command == .loadRepositories else { return command == .loadFolders ? .folders([]) : nil }
            await gate.wait()
            return .repositories([Repository(name: "acme/tools"), Repository(name: "acme/toolbox")])
        }
        let window = TestWindow(client, size: .init(width: 500, height: 540)) { ProjectChooser(host: $0) { place, _ in chosenPlaces.all.append(place) } }
        defer { window.close() }
        let editor = try await editor(in: window.window)
        await write(typed, in: editor, of: window, thenReturn: false)
        await gate.open()
        await eventually { await client.answered.contains(.loadRepositories) }
        await write("", in: editor, of: window)
        await eventually { !chosenPlaces.all.isEmpty }
        #expect(chosenPlaces.all.map(\.text) == [chosen])
    }

    /// From Info to the new agent, or back to the list with the reason.
    @Test(arguments: [false, true]) func anAgentIsStartedOverElsewhere(fails: Bool) async throws {
        var old = placeAgent(state: .working, path: "/tmp/shop")
        old.projectReason = "It’s about the shop."
        let new = placeAgent(state: .queued, path: "acme/tools"), id = old.id, client = client([old, new], fails: fails, started: new.id)
        let window = TestWindow(client) { AgentDetail(host: $0, agentID: id) }
        defer { window.close() }
        await eventually { window.shell.page != nil }
        window.shell.page?.toggleInfo()
        await window.settle(1)
        // The button is somewhere in the column on the right.
        for y in stride(from: 650.0, to: 200, by: -12) where window.window.attachedSheet == nil {
            window.click(.init(x: 780, y: y))
            await window.settle(0.1)
        }
        let sheet = try #require(window.window.attachedSheet), editor = try await editor(in: sheet)
        // Where it is already isn't offered.
        await write("shop", in: editor, of: window)
        await window.settle(0.3)
        #expect(await !client.commands.contains(.startOver(id, in: shop)))
        editor.string = ""
        await write("acme/tools", in: editor, of: window, thenReturn: false)
        #expect(await !client.commands.contains(.startOver(id, in: tools)))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await eventually { await client.commands.contains(.startOver(id, in: tools)) }
        #expect(await client.commands.count { $0 == .startOver(id, in: tools) } == 1)
        if fails {
            await window.settle(0.5)
            #expect(window.window.attachedSheet != nil && window.model.selectedAgent == nil)
        } else {
            #expect(await eventually { window.model.selectedAgent?.agent == new.id })
        }
    }
}

@MainActor private final class Chosen { var all: [Place] = [] }

private struct SheetHarness<Sheet: View>: View {
    @State private var isShown = true
    @ViewBuilder let sheet: () -> Sheet
    var body: some View { Color.clear.sheet(isPresented: $isShown, content: sheet) }
}

private struct PickerHarness: View {
    let host: HostModel
    @Environment(AppModel.self) private var app
    @State private var path = "/tmp/shop"
    var body: some View { Form { ProjectPicker(host: app.hosts.first ?? host, path: $path).pickerStyle(.inline) }.formStyle(.grouped) }
}

private struct CardHarness: View {
    let host: HostModel
    let id: Agent.ID
    var body: some View { if let agent = host.agent(id) { RequestCard(host: host, agent: agent) } }
}
