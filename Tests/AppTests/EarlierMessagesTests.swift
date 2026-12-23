@testable import Redcar
import AppKit
import RedcarModel
import SwiftUI
import Testing

private func entry(_ number: Int) -> TranscriptItem {
    .init(id: "\(number)", date: .distantPast, kind: .assistant(text: "Message \(number). " + String(repeating: "Some more words. ", count: number % 7 * 8)))
}

/// Notes a value whenever the run loop is done and goes to sleep, as that is what gets drawn. In between, SwiftUI
/// may put a view in the wrong place and correct it at once.
@MainActor private final class Drawn {
    private(set) var values: [CGFloat] = []
    private var observer: CFRunLoopObserver?

    init(_ value: @escaping @MainActor () -> CGFloat) {
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.values.append(value()) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func stop() { CFRunLoopObserverInvalidate(observer) }
}

/// A conversation on another Mac arrives newest first.
@MainActor @Suite(.serialized) struct EarlierMessagesTests {
    /// Answers once the test lets it, after the newest entries have come as an update.
    private func arriving(_ gate: Gate) -> (Agent, ScriptedHost) {
        let agent = testAgent()
        return (agent, ScriptedHost([agent]) { command in
            guard case .openTranscript = command else { return nil }
            await gate.wait()
            return .transcript((0..<400).map(entry))
        })
    }

    @Test func itIsKnownWhetherAConversationIsWhole() async {
        let gate = Gate(), (agent, client) = arriving(gate), host = await connected(client), model = TranscriptModel()
        let opening = Task { await host.openTranscript(agent.id) }
        await eventually { await client.commands.count == 1 }
        #expect(!host.hasWholeTranscript(agent.id) && host.isLoadingTranscript(agent.id))
        await client.send(.transcript(agent.id, (300..<400).map(entry)))
        await eventually { host.transcripts[agent.id]?.count == 100 }
        model.show(host.transcripts[agent.id] ?? [], isWhole: host.hasWholeTranscript(agent.id))
        #expect(await eventually { model.rows != nil && model.hasEarlier })
        await gate.open()
        await opening.value
        #expect(host.hasWholeTranscript(agent.id) && !host.isLoadingTranscript(agent.id))
        model.show(host.transcripts[agent.id] ?? [], isWhole: host.hasWholeTranscript(agent.id))
        #expect(await eventually { !model.hasEarlier && model.rows?.count == 400 })
        host.closeTranscript(agent.id)
        #expect(!host.hasWholeTranscript(agent.id))
    }

    @Test func aCutHalfwayIsSaidInTheConversationAndNotInAnAlert() async {
        let agent = testAgent(), gate = Gate(), client = ScriptedHost([agent]) { command in
            guard case .openTranscript = command else { return nil }
            await gate.wait()
            throw HostError("Not connected.")
        }
        let host = await connected(client), opening = Task { await host.openTranscript(agent.id) }
        await eventually { await client.commands.count == 1 }
        await client.send(.transcript(agent.id, [entry(9)]))
        await eventually { host.transcripts[agent.id] != nil }
        await gate.open()
        await opening.value
        #expect(host.problem == nil && !host.hasWholeTranscript(agent.id) && !host.isLoadingTranscript(agent.id))
    }

    @Test(arguments: [0, 700]) func theViewStaysPutWhenTheRestArrives(up: CGFloat) async throws {
        let gate = Gate(), (agent, client) = arriving(gate)
        let window = TestWindow(client) { AgentDetail(host: $0, agentID: agent.id) }
        await eventually { await client.commands.contains(.openTranscript(agent.id)) }
        await client.send(.transcript(agent.id, (300..<400).map(entry)))
        let scroll = try #require(await window.waitFor(NSScrollView.self) { ($0.documentView?.frame.height ?? 0) > 2000 })
        func toEnd() -> CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY }
        func height() -> CGFloat { scroll.documentView?.frame.height ?? 0 }
        func atRest() async -> [CGFloat] { await window.rest { [toEnd(), height()] } }
        _ = await atRest()
        if up > 0 {
            // What a trackpad does, as far as SwiftUI can tell.
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            for _ in 0..<Int(up / 70) {
                scroll.contentView.scroll(to: .init(x: 0, y: scroll.contentView.bounds.minY - 70))
                scroll.reflectScrolledClipView(scroll.contentView)
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
                await window.settle(0.05)
            }
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        let place = await atRest(), before = place[0], short = place[1]
        #expect(before > up - 100)
        await gate.open()
        let seen = Drawn(toEnd)
        await eventually(within: .seconds(20)) { height() > short + 2000 }
        _ = await atRest()
        seen.stop()
        #expect(height() > short + 2000)
        let moved = seen.values.enumerated().filter { abs($0.element - before) >= 10 }.map { "\($0.offset): \($0.element)" }
        #expect(seen.values.count > 5)
        #expect(moved.isEmpty, "\(before) from the end at first, \(toEnd()) at last, \(seen.values.count) times drawn")
        window.close()
    }

    @Test func aPersonWhoScrollsMeanwhileIsNotHeldBack() {
        var follower = BottomFollower()
        /// Where the view has to go, after everything that hears of a position has.
        func moved(_ offset: CGFloat, _ distance: CGFloat) -> CGFloat? {
            let position = BottomFollower.Position(offset: offset, distanceToEnd: distance)
            defer { _ = follower.moved(to: position) }
            return follower.offsetAfterGrowth(to: position)
        }
        #expect(moved(1000, 0) == nil && moved(800, 200) == nil)
        #expect(moved(800, 5200) == 5800)
        // The rows there turn out to be higher.
        #expect(moved(5800, 230) == 5830)
        #expect(moved(5830, 200) == nil)
        #expect(moved(5700, 330) == nil)
        #expect(moved(5700, 340) == 5710)
    }
}
