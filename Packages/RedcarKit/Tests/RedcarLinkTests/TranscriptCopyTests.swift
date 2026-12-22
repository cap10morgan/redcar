import Foundation
@testable import RedcarLink
import RedcarModel
import Synchronization
import Testing

/// A Mac with one long conversation, handed out in parts.
private actor LongHost: HostClient {
    let demo = DemoHost(), agent = DemoHost.reviewAgent
    private var items: [(item: TranscriptItem, revision: Int)] = []
    private var revision = 0
    private var run = UUID()
    private var listeners: [AsyncStream<HostUpdate>.Continuation] = []
    /// The places of all entries that were sent, in the order they were.
    private(set) var sent: [Int] = []
    var parts = 0

    init(count: Int, size: Int) {
        let text = String(repeating: "x", count: size)
        items = (0..<count).map { (TranscriptItem(id: "\($0)", kind: .assistant(text: "\($0) \(text)")), 1) }
        revision = 1
    }

    var all: [TranscriptItem] { items.map(\.item) }

    func updates() async -> AsyncStream<HostUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: HostUpdate.self)
        listeners.append(continuation)
        let state = await demo.updates().first { _ in true }
        if let state { continuation.yield(state) }
        return stream
    }

    func put(_ item: TranscriptItem, tells: Bool = true) {
        revision += 1
        if let i = items.firstIndex(where: { $0.item.id == item.id }) { items[i] = (item, revision) } else { items.append((item, revision)) }
        if tells { for listener in listeners { listener.yield(.transcript(agent, [item])) } }
    }

    func countAnew() { run = UUID() }
    /// As the engine does when a viewer has fallen behind.
    func sendState() async {
        guard let state = await demo.updates().first(where: { _ in true }) else { return }
        for listener in listeners { listener.yield(state) }
    }

    func perform(_ command: HostCommand) async throws -> HostResult {
        guard case .loadTranscriptPart(_, let since, let before) = command else { return try await demo.perform(command) }
        parts += 1
        let seen = since?.run == run ? since?.revision ?? 0 : 0
        var place = since?.run == run ? before ?? items.count : items.count, room = 200_000, entries: [TranscriptPart.Entry] = []
        while place > 0, room > 0 {
            place -= 1
            guard items[place].revision > seen else { continue }
            entries.insert(.init(place: place, item: items[place].item), at: 0)
            if case .assistant(let text) = items[place].item.kind { room -= text.count }
        }
        sent += entries.map(\.place)
        return .transcriptPart(TranscriptPart(entries: entries, mark: .init(run: run, revision: revision), rest: place))
    }
}

/// The entries as the app keeps them: what arrives by itself, on top of what was loaded.
private final class Reader: Sendable {
    private let shown = Mutex<[String]>([])
    private let task = Mutex<Task<Void, Never>?>(nil)
    init(_ client: any HostClient) {
        let following = Task { [weak self] in
            for await update in await client.updates() {
                if case .transcript(_, let items) = update { self?.shown.withLock { $0 += items.map(\.id) } }
            }
        }
        task.withLock { $0 = following }
    }
    deinit { task.withLock { $0 }?.cancel() }
    var ids: [String] { shown.withLock { $0 } }
}

@Suite(.timeLimit(.minutes(1)))
struct TranscriptCopyTests {
    private func load(_ remote: RemoteHost, _ host: LongHost) async throws -> [TranscriptItem] {
        guard case .transcript(let items) = try await remote.perform(.openTranscript(host.agent)) else { throw HostError("No transcript") }
        return items
    }

    /// In one message this would be refused.
    @Test func aConversationOfAnySizeArrivesNewestFirst() async throws {
        let long = LongHost(count: 400, size: 50_000), host = try await TestHost(long).start()
        let remote = await host.remote(host.newDevice()), reader = Reader(remote)
        await eventually("it connects") { await remote.connection == .connected }
        let items = try await load(remote, long)
        #expect(await items == long.all)
        #expect(await long.sent.count == 400)
        await eventually("the newest are shown") { reader.ids == ["396", "397", "398", "399"] }

        // Opened again after a few changes, only those come.
        await long.put(TranscriptItem(id: "7", kind: .note("changed")), tells: false)
        await long.put(TranscriptItem(id: "new", kind: .note("new")), tells: false)
        #expect(try await load(remote, long) == long.all)
        let sent = await long.sent
        #expect(sent.suffix(2) == [7, 400] && sent.count == 402)
        await eventually("they are shown too") { reader.ids.suffix(2) == ["7", "new"] }

        // A Mac that restarted counts anew.
        await long.countAnew()
        #expect(try await load(remote, long) == long.all)
        #expect(await long.sent.count == 803)
        // Closing forgets it.
        _ = try await remote.perform(.closeTranscript(long.agent))
        #expect(try await load(remote, long) == long.all)
        await remote.stop()
    }

    @Test func onASlowConnectionTheRestGetsThroughInBetween() async throws {
        let long = LongHost(count: 60, size: 50_000), host = try await TestHost(long).start()
        let proxy = try Proxy(to: host.endpoint, delay: .milliseconds(100))
        let remote = await host.remote(host.newDevice(), via: try await proxy.start())
        await eventually("it connects") { await remote.connection == .connected }
        let start = ContinuousClock.now
        let loading = Task { try await load(remote, long) }
        await eventually("it is under way") { await long.parts > 1 }
        let asked = ContinuousClock.now
        _ = try await remote.perform(.retitle(long.agent, "Meanwhile"))
        let answered = asked.duration(to: .now)
        // News keep coming, and the viewer loses its place and gets a whole state now and then.
        for i in 0..<20 {
            await long.put(TranscriptItem(id: "news \(i)", kind: .note("\(i)")), tells: i.isMultiple(of: 2))
            if i.isMultiple(of: 5) { await long.sendState() }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await load(remote, long) == long.all)
        let whole = start.duration(to: .now)
        #expect(try await loading.value.count >= 60)
        #expect(answered < whole / 2, "\(answered) of \(whole)")
        #expect(await long.sent.count < 60 * 2, "nothing starts over")
        await remote.stop()
        proxy.stop()
    }

    @Test func whatArrivedBeforeTheConnectionBrokeCounts() async throws {
        let long = LongHost(count: 60, size: 50_000), host = try await TestHost(long).start()
        let proxy = try Proxy(to: host.endpoint, delay: .milliseconds(50))
        let remote = await host.remote(host.newDevice(), via: try await proxy.start())
        await eventually("it connects") { await remote.connection == .connected }
        let loading = Task { try await load(remote, long) }
        for part in [4, 8] {
            await eventually("part \(part)") { await long.parts >= part }
            await long.put(TranscriptItem(id: "missed \(part)", kind: .note("while away")), tells: false)
            proxy.cut()
        }
        await eventually("it is back") { await remote.connection == .connected && host.served.all.count == 3 }
        // As the app does after each reconnect.
        #expect(try await load(remote, long) == long.all)
        #expect(try await loading.value == long.all)
        // At most the part that was on its way each time.
        #expect(await long.sent.count <= 60 + 2 + 2 * 4)
        await remote.stop()
        proxy.stop()
    }

    @Test func closingWhileItLoadsEndsIt() async throws {
        let long = LongHost(count: 60, size: 50_000), host = try await TestHost(long).start()
        let proxy = try Proxy(to: host.endpoint, delay: .milliseconds(50))
        let remote = await host.remote(host.newDevice(), via: try await proxy.start())
        let loading = Task { try await load(remote, long) }
        await eventually("it is under way") { await long.parts > 2 }
        _ = try await remote.perform(.closeTranscript(long.agent))
        await #expect(throws: CancellationError.self) { try await loading.value }
        #expect(try await load(remote, long) == long.all)
        await remote.stop()
        proxy.stop()
    }
}
