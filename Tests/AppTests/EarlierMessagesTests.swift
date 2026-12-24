@testable import Redcar
import AppKit
import RedcarModel
import SwiftUI
import Testing

private func entry(_ number: Int) -> TranscriptItem {
    .init(id: "\(number)", date: .distantPast, kind: .assistant(text: "Message \(number). " + String(repeating: "Some more words. ", count: number % 7 * 8)))
}

/// Calls something whenever the run loop is done and goes to sleep, as what is there then gets drawn. In between,
/// SwiftUI may put a view in the wrong place and correct it at once.
@MainActor private final class Drawn {
    private(set) var count = 0
    private var observer: CFRunLoopObserver?

    init(_ look: @escaping @MainActor () -> Void) {
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.count += 1
                look()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func stop() { CFRunLoopObserverInvalidate(observer) }
}

/// Where the lines of text in a view begin, as drawn. The positions a scroll view reports won't do: the height of rows
/// that aren't on screen is a guess, which changes while nothing seems to move, and the other way round.
@MainActor private struct TextLines {
    private let tops: [Double]
    private let range: ClosedRange<Double>

    /// Nil if there is hardly any text.
    init?(_ view: NSView) {
        guard view.bounds.width > 600, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: picture)
        guard let data = picture.bitmapData else { return nil }
        let scale = picture.pixelsWide / Int(view.bounds.width), samples = picture.samplesPerPixel
        // In the middle, away from the bars at the top and bottom. The background is clear and text may be black, so
        // how opaque a pixel is counts too.
        let hasText = (150 * scale..<picture.pixelsHigh - 250 * scale).map { y in
            (150 * scale * samples..<270 * scale * samples).contains { data[y * picture.bytesPerRow + $0] > 60 }
        }
        tops = hasText.indices.dropFirst().filter { hasText[$0] && !hasText[$0 - 1] }.map { Double($0) / Double(scale) }
        range = 0...Double(hasText.count) / Double(scale)
        guard tops.count > 5 else { return nil }
    }

    /// How many points the text went down since then. Nil if this is other text. Every row is put on a whole pixel by
    /// itself, so one point more or less is no difference.
    func moved(since old: Self) -> Double? {
        func isSame(_ by: Double) -> Bool {
            func fits(_ some: [Double], _ others: [Double], _ by: Double) -> Bool {
                some.allSatisfy { top in !range.contains(top + by - 2) || !range.contains(top + by + 2) || others.contains { abs($0 - top - by) <= 1 } }
            }
            return fits(old.tops, tops, by) && fits(tops, old.tops, -by)
        }
        return (0...Int(range.upperBound / 2)).lazy.flatMap { [Double($0), -Double($0)] }.first(where: isSame)
    }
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

    @Test(arguments: [0, 350, 700, 1400]) func theViewStaysPutWhenTheRestArrives(up: CGFloat) async throws {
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
        let text = try #require(TextLines(scroll))
        await gate.open()
        var moves: [Double?] = []
        let seen = Drawn { moves.append(TextLines(scroll)?.moved(since: text)) }
        await eventually(within: .seconds(20)) { height() > short + 2000 }
        _ = await atRest()
        seen.stop()
        #expect(height() > short + 2000)
        #expect(seen.count > 5)
        #expect(moves.allSatisfy { $0 == 0 }, "\(moves), and from \(before) to \(toEnd()) from the end")
        window.close()
    }

    /// The rows above arrive, and the height of all of them is guessed anew each time one is measured.
    @Test(arguments: [false, true]) func aRowOnScreenIsWhatStays(isRowFirst: Bool) {
        var follower = BottomFollower()
        func moved(_ offset: CGFloat, _ distance: CGFloat, _ first: String) -> CGFloat? {
            let position = BottomFollower.Position(offset: offset, distanceToEnd: distance, firstRow: first)
            defer { _ = follower.moved(to: position) }
            return follower.offsetToStay(at: position)
        }
        func row(_ id: String, _ top: CGFloat, _ first: String) -> CGFloat? { follower.offsetToStay(with: id, at: .init(top: top, firstRow: first)) }
        #expect(row("far", 100, "c") == nil && row("near", 1150, "c") == nil)
        #expect(moved(1000, 0, "c") == nil && moved(800, 200, "c") == nil)
        if isRowFirst {
            #expect(row("near", 6100, "a") == 5750)
            #expect(moved(800, 5200, "a") == 5750)
        } else {
            // The row isn't there yet, so this is as good as it gets.
            #expect(moved(800, 5200, "a") == 5800)
            #expect(moved(5800, 200, "a") == nil)
            #expect(row("near", 6100, "a") == 5750)
        }
        #expect(moved(5750, 250, "a") == nil)
        // Rows further down, which nobody sees, turn out to be higher.
        #expect(moved(5750, 330, "a") == nil)
        // And one above.
        #expect(row("near", 6130, "a") == 5780)
        #expect(moved(5780, 330, "a") == nil)
        // From here on the person decides.
        #expect(moved(5700, 410, "a") == nil)
        #expect(row("near", 6140, "a") == nil && moved(5700, 420, "a") == nil)
    }

    /// A row can become part of a group when more of the group arrives.
    @Test func newMessagesDoNotMoveTheViewWhenItsRowIsGone() {
        var follower = BottomFollower()
        func moved(_ offset: CGFloat, _ distance: CGFloat, _ first: String) -> CGFloat? {
            let position = BottomFollower.Position(offset: offset, distanceToEnd: distance, firstRow: first)
            defer { _ = follower.moved(to: position) }
            return follower.offsetToStay(at: position)
        }
        _ = follower.offsetToStay(with: "gone", at: .init(top: 1150, firstRow: "c"))
        #expect(moved(1000, 0, "c") == nil && moved(800, 200, "c") == nil)
        #expect(moved(800, 5200, "a") == 5800)
        #expect(moved(5800, 200, "a") == nil)
        #expect(moved(5800, 260, "a") == nil && moved(5800, 320, "a") == nil)
    }
}
