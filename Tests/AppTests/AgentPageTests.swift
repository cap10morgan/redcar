@testable import Redcar
import AppKit
import RedcarModel
import SwiftUI
import Testing

@MainActor @Suite struct AgentCompletionTests {
    private func model(_ client: ScriptedHost) async -> (CompletionModel, HostModel) { (CompletionModel(), await connected(client)) }

    @Test func lettersTypedAfterTheSearchAreReplacedToo() async {
        let (model, host) = await model(ScriptedHost { _ in .files(["Sources/Cart/CartTotal.swift"]) })
        var text = "Look at @Cart"
        model.cursor = text.utf16.count
        await model.update(text, in: "/tmp/shop", on: host)
        text += "Total"
        model.cursor = text.utf16.count
        #expect(model.handle(.complete, in: &text))
        #expect(text == "Look at @Sources/Cart/CartTotal.swift ")
        #expect(model.cursor == text.utf16.count)
    }

    @Test func aFailedSearchLeavesNoOldSuggestions() async {
        let client = ScriptedHost { _ in .files(["a.swift"]) }, (model, host) = await model(client)
        model.cursor = 2
        await model.update("@a", in: "/tmp/shop", on: host)
        #expect(model.suggestions.map(\.id) == ["a.swift"])
        await client.change { _ in throw HostError("Not connected.") }
        await model.update("@a", in: "/tmp/shop", on: host)
        #expect(model.suggestions.isEmpty)
    }

    @Test func eachFolderHasItsOwnCommands() async {
        let client = ScriptedHost { command in
            guard case .listSlashCommands(let folder) = command else { return nil }
            return .slashCommands([.init(name: "review-" + (folder as NSString).lastPathComponent, detail: "")])
        }
        let (model, host) = await model(client)
        model.cursor = 4
        await model.update("/rev", in: "/tmp/shop", on: host)
        await model.update("/rev", in: "/tmp/shop", on: host)
        #expect(await client.commands.count == 1)
        await model.update("/rev", in: "/tmp/site", on: host)
        #expect(model.suggestions.map(\.id) == ["review-site"])
    }
}

@Suite struct AgentLinkTests {
    @Test(arguments: [
        ("https://example.com", LinkAction.open), ("mailto:sam@example.com", .open),
        ("shortcuts://run-shortcut?name=x", .nothing), ("javascript:alert(1)", .nothing), ("x-apple.systempreferences:", .nothing),
        ("file:///tmp/shop/Compare.command", .reveal("/tmp/shop/Compare.command")), ("Sources/My%20Cart.swift#L14", .reveal("/tmp/shop/Sources/My Cart.swift")),
    ])
    func onlyWebPagesOpen(_ link: String, _ action: LinkAction) throws {
        #expect(LinkAction(try #require(URL(string: link)), folder: "/tmp/shop") == action)
    }

    @Test func filesOnAnotherMacCannotBeShown() throws {
        #expect(LinkAction(try #require(URL(string: "file:///tmp/shop/a.swift")), folder: nil) == .nothing)
    }
}

@MainActor @Suite struct AgentWordingTests {
    @Test func severalRulesAreSaidOneByOne() {
        #expect(PermissionRule.inWords(["Bash(npm test:*)", "Bash(git add:*)"]) == ["any command that starts with “npm test”", "any command that starts with “git add”"].formatted(.list(type: .and)))
        #expect(PermissionRule.inWords(["Edit"]) == "every use of Edit")
    }

    /// When Claude can't describe the question, the answer can still be for that very question.
    @Test func aStandingAnswerNeedsADescriptionOrAnExample() {
        let draft = Trigger(name: "Always", when: .agent(.init(moment: .asks, example: "Which one?")), then: .reply(text: "Red"))
        let exact = Trigger.standingAnswer("Red ", about: " ", draft: draft, question: nil, from: nil)
        #expect(exact?.when == .agent(.init(moment: .asks, example: "Which one?")))
        #expect(exact?.then == .reply(text: "Red"))
        #expect(exact?.isOn == true)
        #expect(Trigger.standingAnswer("Red", about: "", draft: nil, question: "Which one?", from: nil) == nil)
        #expect(Trigger.standingAnswer("", about: "which colour", draft: draft, question: nil, from: nil) == nil)
        #expect(Trigger.standingAnswer("Red", about: "which colour", draft: nil, question: "Which one?", from: nil)?.when == .agent(.init(moment: .asks, about: "which colour", example: "Which one?")))
    }

    @Test func onlyAnOpenPullRequestIsTheCurrentOne() {
        func pull(_ number: Int, _ state: Agent.PullRequest.State) -> Agent.PullRequest { .init(number: number, url: URL(filePath: "/"), state: state) }
        var agent = testAgent()
        agent.pullRequest = pull(12, .open)
        // Merged since the agent's last turn.
        #expect(ShipSheet.pullRequest(of: agent, in: ShipPlan(pullRequest: pull(12, .merged)))?.isOver == true)
        #expect(ShipSheet.pullRequest(of: agent, in: ShipPlan())?.number == 12)
        // Opened a moment ago, after the plan was made.
        agent.pullRequest = pull(13, .draft)
        #expect(ShipSheet.pullRequest(of: agent, in: ShipPlan(pullRequest: pull(12, .merged))) == pull(13, .draft))
        agent.pullRequest = pull(12, .merged)
        #expect(ShipSheet.pullRequest(of: agent, in: ShipPlan(pullRequest: pull(13, .open))) == pull(13, .open))
    }

    @Test(arguments: [ColorScheme.light, .dark]) func changeCountsCanBeRead(_ scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        func brightness(_ color: Color, on back: Double) -> Double {
            let c = color.resolve(in: environment), a = Double(c.opacity)
            return 0.2126 * (Double(c.linearRed) * a + back * (1 - a)) + 0.7152 * (Double(c.linearGreen) * a + back * (1 - a)) + 0.0722 * (Double(c.linearBlue) * a + back * (1 - a))
        }
        let front = brightness(.carRedFill, on: 0)
        #expect(1.05 / (front + 0.05) >= 4.5, "white on a red button")
        let back = scheme == .light ? 1 : 0.013
        for color in [Color.addedLines, .removedLines] {
            let front = brightness(color, on: back)
            #expect((max(front, back) + 0.05) / (min(front, back) + 0.05) >= 4.5)
        }
    }
}

@Suite struct AgentCommentTests {
    private func file(_ lines: [String]) -> FileDiff {
        FileDiff(.init(path: "a.swift", status: .modified, added: lines.count, removed: 0, diff: "@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+" + $0 }.joined(separator: "\n")))
    }
    private let comment = AgentDraft.Comment(path: "a.swift", line: 2, isRemoved: false, code: "two", text: "Why?")

    @Test func aCommentFollowsItsLine() {
        #expect(file(["one", "two"]).line(of: comment)?.number == 2)
        #expect(file(["zero", "one", "two"]).line(of: comment)?.number == 3)
        #expect(file(["two", "one", "x", "two"]).line(of: comment)?.number == 1)
        #expect(file(["one"]).line(of: comment) == nil)
        var removed = comment
        removed.isRemoved = true
        #expect(file(["one", "two"]).line(of: removed) == nil)
    }

    @Test func finishingKeepsOnlyWhatWasWritten() {
        var draft = AgentDraft(unfinished: comment)
        draft.finishComment()
        #expect(draft == AgentDraft(comments: [comment]))
        draft.unfinished = comment
        draft.unfinished?.text = " \n"
        draft.finishComment()
        #expect(draft == AgentDraft(comments: [comment]))
    }
}

@Suite struct BottomFollowerTests {
    /// Someone opens a row near the end, and it grows by more than a screen, a little at a time.
    @Test func whatIsOpenedStaysPut() {
        var follower = BottomFollower()
        func follows(_ offset: CGFloat, _ distance: CGFloat) -> Bool { follower.moved(to: .init(offset: offset, distanceToEnd: distance)) }
        _ = follows(1000, 0)
        follower.hold()
        #expect([0, 20, 35, 500, 900].filter { follows(1000, $0) }.isEmpty)
        // Rows further up turn out to be higher than expected.
        #expect(!follows(1100, 900))
        #expect(!follows(1100, 10))
        #expect(!follower.isFollowing)
    }

    @Test(arguments: [false, true]) func scrollingBackToTheEndFollowsAgain(isScrolling: Bool) {
        var follower = BottomFollower()
        _ = follower.moved(to: .init(offset: 1000, distanceToEnd: 0))
        follower.hold()
        _ = follower.moved(to: .init(offset: 1000, distanceToEnd: 300))
        _ = follower.moved(to: .init(offset: 1300, distanceToEnd: 0), isScrolling: isScrolling)
        #expect(follower.isFollowing)
        let follows = follower.moved(to: .init(offset: 1300, distanceToEnd: 60))
        #expect(follows)
    }
}

@MainActor @Suite struct AgentTranscriptRowTests {
    private func rows(_ items: [TranscriptItem], expanded: Set<String> = []) async -> [TranscriptRow] {
        await TranscriptRowBuilder().rows(for: items, expanded: expanded, budget: .seconds(5)).rows
    }
    private func tool(_ name: String, _ detail: String = "", _ status: TranscriptItem.ToolUse.Status = .done) -> TranscriptItem {
        .init(id: name + detail, kind: .tool(.init(name: name, detail: detail, status: status)))
    }

    @Test func notesAboutItsProjectComeBeforeWhatStartedAnAgent() async {
        func said(_ id: String) -> TranscriptItem { .init(id: id, kind: .user(text: "Do it", answeredBy: "Tickets", imageCount: 0)) }
        #expect(TranscriptRow.opening(of: await rows([.init(kind: .note("Redcar chose shop")), said("1"), said("2")])) == "1")
        #expect(TranscriptRow.opening(of: await rows([.init(kind: .note("Redcar chose shop"))])) == nil)
    }

    @Test func aQuestionIsSaidInWordsAndApartFromTools() async {
        let rows = await rows([tool("Read", "a"), tool("Bash", "b"), tool("AskUserQuestion", "Percentage or amount?"), tool("ExitPlanMode")])
        #expect(rows.map(\.content) == [
            .toolGroup(ToolGroup(summary: "Read 1 file, ran 1 command", running: nil, failures: 0)),
            .milestone("Asked: Percentage or amount?", symbol: "questionmark.bubble"), .milestone("Plan approved", symbol: "map"),
        ])
    }

    @Test func aQuestionThatIsStillOpenIsOnTheCardOnly() async {
        let items = [tool("Read", "a"), tool("AskUserQuestion", "Percentage or amount?", .running)]
        #expect(await rows(items).count == 1)
        #expect(TranscriptSearch.matches(for: "Percentage", in: items).isEmpty)
    }

    @Test func aLongReplyIsDrawnInPieces() async {
        let lines = (0..<250).map { "line \($0)" }
        let code = await rows([.init(id: "a", kind: .assistant(text: "```swift\n" + lines.joined(separator: "\n") + "\n```"))])
        #expect(code.count == 4)
        guard case .assistant(.codeTitle(let language, let all), _, _)? = code.first?.content else { Issue.record("No title"); return }
        #expect(language == "swift")
        #expect(all == lines.joined(separator: "\n"))
        let shown = code.dropFirst().compactMap { row -> String? in if case .assistant(.code(_, let text), _, _) = row.content { text } else { nil } }
        #expect(shown.joined(separator: "\n") == all)
        #expect(TranscriptSearch.row(showing: "line 249", of: "a", in: code) == code.last?.id)

        let paragraph = await rows([.init(id: "a", kind: .assistant(text: lines.joined(separator: "\n")))])
        let texts = paragraph.compactMap { row -> String? in if case .assistant(.paragraph(let text), _, _) = row.content { String(text.characters) } else { nil } }
        #expect(texts.count == 3)
        #expect(texts.joined(separator: "\n") == lines.joined(separator: "\n"))

        let list = await rows([.init(id: "a", kind: .assistant(text: lines.map { "- " + $0 }.joined(separator: "\n")))])
        #expect(list.map { if case .assistant(.list(let items), _, _) = $0.content { items.count } else { 0 } } == [100, 100, 50])
    }

    /// While more is written, what is already there must not change.
    @Test func earlierPiecesStayTheSame() async {
        func reply(_ count: Int) async -> [TranscriptRow] { await rows([.init(id: "a", date: .distantPast, kind: .assistant(text: "```\n" + (0..<count).map { "line \($0)" }.joined(separator: "\n")))]) }
        func blocks(_ rows: [TranscriptRow]) -> [MarkdownBlock] { rows.compactMap { if case .assistant(let block, _, _) = $0.content { block } else { nil } } }
        let before = await reply(310), after = await reply(320)
        #expect(before.map(\.id) == after.map(\.id))
        #expect(blocks(before)[1...3] == blocks(after)[1...3])
    }
}

@MainActor @Suite(.serialized) struct AgentWindowTests {
    /// Return sends the message, and then Undo must have something to go back to.
    @Test func undoWorksAfterTheTextWasReplaced() async throws {
        let agent = testAgent(), client = ScriptedHost([agent])
        let window = TestWindow(client) { AgentDetail(host: $0, agentID: agent.id) }
        let view = try #require(await window.waitFor(ComposerTextView.TextView.self))
        view.insertText("Hello there", replacementRange: NSRange(location: NSNotFound, length: 0))
        // Between two key presses.
        view.undoManager?.endUndoGrouping()
        view.undoManager?.beginUndoGrouping()
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await eventually { view.string.isEmpty }
        #expect(view.string.isEmpty)
        #expect(await client.commands.contains(.reply(agent.id, .text("Hello there"), requestID: nil)))
        view.undoManager?.undo()
        #expect(view.string == "Hello there")
        #expect(window.host.message(to: agent.id).draft.text == "Hello there")
        window.close()
    }

    /// One layer for all of it takes gigabytes, and stays empty beyond some height.
    @Test func aLongChangeIsNeverOnePicture() async throws {
        let detail = "/tmp/shop/cart.py\n\n@@ -0,0 +1,10000 @@\n" + (0..<10_000).map { "+line \($0) " + String(repeating: "x", count: 50) }.joined(separator: "\n")
        let agent = testAgent(.waiting, .permission(.init(tool: "Write", detail: detail))), client = ScriptedHost([agent])
        for room in [CardRoom.free, .limited, .tight] {
            let window = TestWindow(client, size: .init(width: 600, height: 500)) { AgentCardHarness(host: $0, id: agent.id).environment(\.cardRoom, room) }
            func heights(_ layer: CALayer) -> [CGFloat] { [layer.contents == nil ? 0 : layer.bounds.height] + (layer.sublayers ?? []).flatMap(heights) }
            let layer = try #require(window.window.contentView?.layer)
            await eventually { heights(layer).max() ?? 0 > 200 }
            await window.rest { heights(layer).max() }
            #expect(heights(layer).max() ?? 0 > 200, "nothing is drawn")
            #expect(heights(layer).max() ?? 0 < 3000)
            window.close()
        }
    }

    @Test(arguments: [false, true]) func returnSendsAnAnswerInOwnWords(withCommand: Bool) async throws {
        let agent = testAgent(.waiting, .questions([.init(text: "Which one?", options: [.init(label: "Red")])])), client = ScriptedHost([agent])
        let window = TestWindow(client) { AgentCardHarness(host: $0, id: agent.id) }
        let field = try #require(await window.waitFor(NSTextField.self) { $0.isEditable })
        window.window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("Green", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle(0.2)
        if withCommand {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            #expect(window.window.performKeyEquivalent(with: event))
        } else {
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        await eventually(within: .seconds(2)) { await !client.commands.isEmpty }
        #expect(await client.commands == [.reply(agent.id, .answers(["Which one?": ["Green"]]), requestID: agent.request?.id)])
        window.close()
    }

    /// The message box has the keyboard until someone clicks into the card.
    @Test func theCardsFieldKeepsTheKeyboard() async throws {
        let agent = testAgent(.waiting, .questions([.init(text: "Which one?", options: [.init(label: "Red")])])), client = ScriptedHost([agent])
        let window = TestWindow(client) { AgentDetail(host: $0, agentID: agent.id) }
        defer { window.close() }
        let box = try #require(await window.waitFor(ComposerTextView.TextView.self)), field = try #require(await window.waitFor(NSTextField.self) { $0.isEditable })
        #expect(await eventually { window.window.firstResponder === box })
        await window.settle(0.3)
        window.window.makeFirstResponder(field)
        await window.settle(0.5)
        let editor = try #require(field.currentEditor() as? NSTextView, "the message box took it back")
        #expect(window.window.firstResponder === editor)
        editor.insertText("Green", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle(0.2)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await eventually(within: .seconds(2)) { await client.commands.contains { if case .reply = $0 { true } else { false } } }
        #expect(await client.commands.contains(.reply(agent.id, .answers(["Which one?": ["Green"]]), requestID: agent.request?.id)))
    }

    /// An iPad's window that gets wider or narrower builds the page anew, and the old one goes away after that.
    @Test func theMenusKeepAPageThatWasBuiltAnew() async throws {
        let agent = testAgent(), window = TestWindow(ScriptedHost([agent])) { MovedHarness(host: $0, id: agent.id) }
        defer { window.close() }
        #expect(await eventually { window.shell.page != nil })
        window.shell.isFinding = true
        await window.settle(0.5)
        try #require(window.shell.page).find()
        #expect(await window.waitFor(NSTextField.self) { $0.placeholderString == "Find in conversation" } != nil)
        window.shell.isAddingProject = true
        #expect(await eventually { window.shell.page == nil })
    }

    @Test func openingTheOpenAgentShowsItInsteadOfSeveral() async throws {
        let agents = [testAgent(.waiting, .permission(.init(tool: "Bash", detail: "ls"))), testAgent()]
        let window = TestWindow(ScriptedHost(agents), size: .init(width: 1180, height: 800)) { _ in RootView() }
        defer { window.close() }
        await eventually { window.host.connection == .connected }
        let refs = agents.map { AppModel.AgentRef(host: window.host.id, agent: $0.id) }
        for open in [{ window.model.open(refs[0].agent, on: refs[0].host) }, { window.model.openNextWaiting() }] {
            open()
            await window.settle(0.3)
            window.shell.severalAgents = Set(refs)
            await window.settle(0.3)
            #expect(window.shell.severalAgents.count == 2)
            open()
            #expect(await eventually(within: .seconds(2)) { window.shell.severalAgents.isEmpty })
        }
        #expect(await window.waitFor(ComposerTextView.TextView.self) != nil)
    }

    /// The page can go away while the sheet can't be closed. Git goes on, and a failure is still said.
    @Test(arguments: [false, true]) func aCommitOutlivesItsSheet(fails: Bool) async throws {
        let agent = testAgent(), gate = Gate(), ended = Ended()
        let client = ScriptedHost([agent]) { command in
            switch command {
            case .loadShipPlan: return .shipPlan(ShipPlan(branch: "cart", base: "main", remote: "origin", uncommittedFiles: ["cart.swift"], suggestedMessage: "Fix the cart"))
            case .commit:
                await gate.wait()
                await ended.end(wasCancelled: Task.isCancelled)
                if Task.isCancelled { throw CancellationError() }
                if fails { throw HostError("The hook said no.") }
                return nil
            default: return nil
            }
        }
        let window = TestWindow(client) { ShipHarness(host: $0, id: agent.id) }
        defer { window.close() }
        let message = try #require(await window.waitFor(NSTextField.self) { $0.isEditable })
        await window.settle(0.3)
        // Commit is right below the message.
        let commit = HostCommand.commit(agent.id, message: "Fix the cart"), field = message.convert(message.bounds, to: nil)
        for y in stride(from: field.minY - 10, to: field.minY - 80, by: -10) where await !client.commands.contains(commit) {
            window.click(.init(x: field.minX + 40, y: y))
            await window.settle(0.1)
        }
        #expect(await client.commands.contains(commit))
        window.shell.isFinding = true
        await window.settle(0.5)
        await gate.open()
        #expect(await eventually { await ended.wasCancelled != nil })
        #expect(await ended.wasCancelled == false)
        if fails {
            #expect(await eventually { window.host.problem == "“Commit” didn’t work for “Fix the cart”. The hook said no." })
        } else {
            await window.settle(0.3)
            #expect(window.host.problem == nil)
        }
    }

    /// SwiftUI asks how high the text would be at widths that the box then doesn't get.
    @Test(arguments: [900.0, 1400.0]) func theMessageBoxUsesAllItsWidthAndGrows(width: Double) async throws {
        let agent = testAgent(.waiting, .permission(.init(tool: "Bash", detail: "ls"))), client = ScriptedHost([agent])
        let window = TestWindow(client, size: .init(width: width, height: 700)) { AgentDetail(host: $0, agentID: agent.id) }
        defer { window.close() }
        let box = try #require(await window.waitFor(NSTextView.self) { $0.isEditable && $0.enclosingScrollView != nil }), scroll = try #require(box.enclosingScrollView)
        for text in ["After that, also add the line “Closed on Sundays” to hours.txt.", String(repeating: " And then look at every other file in the project, too.", count: 6)] {
            box.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            await window.rest { [box.frame.width, scroll.contentSize.width, scroll.contentSize.height] }
            #expect(box.frame.width == scroll.contentSize.width && scroll.contentSize.width > 500)
            let layout = try #require(box.layoutManager), container = try #require(box.textContainer)
            layout.ensureLayout(for: container)
            #expect(scroll.contentSize.height >= layout.usedRect(for: container).height - 1, "part of it can't be seen")
        }
        #expect(scroll.contentSize.height > 20)
    }

    /// A row that moved to another group used to be left with the height of an empty row.
    @Test(arguments: [1, 8]) func rowsAreAsHighAsTheirContentAfterAgentsMove(count: Int) async throws {
        var agents = (0..<count).map { testAgent(.queued, title: "Agent \($0): add a discount function to the cart and test it") }
        let client = ScriptedHost(agents), window = TestWindow(client, size: .init(width: 1180, height: 1400)) { _ in RootView() }
        window.model.screen = .agents
        let table = try #require(await window.waitFor(NSTableView.self) { $0.effectiveStyle != .sourceList && $0.numberOfRows > count })
        for (step, state) in [Agent.State.working, .waiting, .working, .finished].enumerated() {
            for index in agents.indices {
                agents[index].state = state
                agents[index].updatedAt = .now.addingTimeInterval(Double(step))
                await client.send(.agent(agents[index]))
                await eventually { window.host.agent(agents[index].id)?.updatedAt == agents[index].updatedAt }
                let heights = await window.rest { (0..<table.numberOfRows).map { table.rect(ofRow: $0).height } }
                #expect(heights.count { $0 > 60 } == agents.count, "\(heights)")
            }
        }
        window.close()
    }

    @Test func everyShortcutOfAnAgentsPageIsInAMenu() async throws {
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
        let all = items(try #require(NSApp.mainMenu))
        for (title, key, modifiers) in [("Find in Conversation", "f", .command), ("Find Next", "g", .command), ("Find Previous", "g", [.command, .shift]), ("Show or Hide Info", "i", [.command, .option])] as [(String, String, NSEvent.ModifierFlags)] {
            let item = all.first { $0.title == title }
            #expect(item?.keyEquivalent.lowercased() == key && item?.keyEquivalentModifierMask.subtracting(.shift) == modifiers.subtracting(.shift), "\(title)")
        }

        let agent = testAgent(), window = TestWindow(ScriptedHost([agent])) { AgentDetail(host: $0, agentID: agent.id) }
        await eventually { window.shell.page != nil }
        window.shell.page?.find()
        #expect(await window.waitFor(NSTextField.self) { $0.placeholderString == "Find in conversation" } != nil)
        window.host.stop()
        window.close()
    }

    /// What an iPhone's page makes room by.
    @Test func whereSomeoneWritesIsKnown() async throws {
        let written = Agent.Question(text: "Which one?", options: [.init(label: "Red")])
        var agent = testAgent(.waiting, .questions([written]))
        let client = ScriptedHost([agent]), id = agent.id
        var isWriting = false
        let window = TestWindow(client) { AgentCardHarness(host: $0, id: id).onPreferenceChange(IsWriting.self) { value in MainActor.assumeIsolated { isWriting = value } } }
        let field = try #require(await window.waitFor(NSTextField.self) { $0.isEditable })
        #expect(!isWriting)
        window.window.makeFirstResponder(field)
        #expect(await eventually { isWriting })
        // Answered elsewhere.
        agent.request = nil
        await client.send(.agent(agent))
        #expect(await eventually { !isWriting })
        window.close()
    }

    @Test(arguments: [("", true), ("Sort this", false)]) func onlyANewCommentTakesTheKeyboard(text: String, takes: Bool) async throws {
        let agent = testAgent(.working)
        let client = ScriptedHost([agent]) { if case .loadChanges = $0 { .changes(DemoHost.sampleChanges) } else { nil } }
        let window = TestWindow(client) { ChangesHarness(host: $0, id: agent.id) }
        await eventually { window.host.agent(agent.id) != nil }
        window.host.message(to: agent.id).draft.unfinished = .init(path: DemoHost.sampleChanges.files[0].path, line: 16, isRemoved: false, code: "        let subtotal = items.reduce(0) { $0 + $1.price }", text: text)
        let view = try #require(await window.waitFor(ComposerTextView.TextView.self))
        await window.settle(0.3)
        #expect((window.window.firstResponder === view) == takes)
        window.close()
    }

    /// The agent goes on working while someone comments on its changes.
    @Test func aCommentBeingWrittenSurvivesNewChanges() async throws {
        let agent = testAgent(.working), line = "        let subtotal = items.reduce(0) { $0 + $1.price }"
        let client = ScriptedHost([agent]) { if case .loadChanges = $0 { .changes(DemoHost.sampleChanges) } else { nil } }
        let window = TestWindow(client) { ChangesHarness(host: $0, id: agent.id) }
        await eventually { window.host.agent(agent.id) != nil }
        let message = window.host.message(to: agent.id)
        message.draft.unfinished = .init(path: DemoHost.sampleChanges.files[0].path, line: 16, isRemoved: false, code: line, text: "")
        let view = try #require(await window.waitFor(ComposerTextView.TextView.self))
        view.insertText("Sort this", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(message.draft.unfinished?.text == "Sort this")
        var changes = DemoHost.sampleChanges
        changes.files[0].diff = changes.files[0].diff?.replacing("@@ -12,9 +12,12 @@ struct CartTotal {\n", with: "@@ -12,9 +12,13 @@ struct CartTotal {\n+    // new\n")
        let newer = changes
        await client.change { if case .loadChanges = $0 { .changes(newer) } else { nil } }
        var changed = agent
        changed.changes = .init(files: 2, added: 10, removed: 3)
        await client.send(.agent(changed))
        await window.settle(0.6)
        let after = try #require(await window.waitFor(ComposerTextView.TextView.self))
        #expect(after.string == "Sort this")
        // Typing goes on where it was, and replaces nothing.
        #expect(window.window.firstResponder === after)
        after.insertText(" by date", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(message.draft.unfinished?.text == "Sort this by date")
        window.close()
    }
}

private struct ChangesHarness: View {
    let host: HostModel
    let id: Agent.ID
    @State private var model = ChangesModel()

    var body: some View {
        if let agent = host.agent(id) { ChangesView(host: host, agent: agent, model: model, draft: Bindable(host.message(to: id)).draft) {} }
    }
}

private actor Ended {
    private(set) var wasCancelled: Bool?
    func end(wasCancelled: Bool) { self.wasCancelled = wasCancelled }
}

/// Goes away when the window is told to show something else.
private struct ShipHarness: View {
    @Environment(ShellModel.self) private var shell
    let host: HostModel
    let id: Agent.ID

    var body: some View {
        if !shell.isFinding, let agent = host.agent(id) { ShipSheet(host: host, agent: agent) }
    }
}

/// Changes what the page is in, as `RootView` does.
private struct MovedHarness: View {
    @Environment(ShellModel.self) private var shell
    let host: HostModel
    let id: Agent.ID

    var body: some View {
        if shell.isAddingProject { EmptyView() } else if shell.isFinding { VStack { AgentDetail(host: host, agentID: id) } } else { AgentDetail(host: host, agentID: id) }
    }
}

private struct AgentCardHarness: View {
    let host: HostModel
    let id: Agent.ID

    var body: some View {
        if let agent = host.agent(id) { RequestCard(host: host, agent: agent) }
    }
}
