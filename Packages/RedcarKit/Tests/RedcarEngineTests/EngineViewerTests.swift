#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// What a viewer knows after listening, the way the app keeps it.
@MainActor
private final class Watcher {
    var state: HostState?
    var states = 0
    var transcripts: [Agent.ID: [TranscriptItem]] = [:]
    var isOver = false
    private var task: Task<Void, Never>?

    init(_ client: any HostClient) {
        task = Task { [weak self] in
            for await update in await client.updates() { self?.receive(update) }
            self?.isOver = true
        }
    }

    func leave() { task?.cancel() }

    private func receive(_ update: HostUpdate) {
        if case .state(let new) = update { state = new; states += 1 } else { state?.apply(update) }
        guard case .transcript(let id, let items) = update else { return }
        for item in items {
            if let i = transcripts[id]?.firstIndex(where: { $0.id == item.id }) { transcripts[id]?[i] = item } else { transcripts[id, default: []].append(item) }
        }
    }
}

@MainActor
@Suite struct EngineViewerTests {
    @Test func twoViewersSeeTheSameAndTranscriptsOnlyWhenOpen() async throws {
        try await withHost(TestHost()) { host in
            let phone = host.engine.client(deviceName: "Sam’s iPhone")
            let here = Watcher(host.client), there = Watcher(phone)
            try await host.wait("both to connect") { here.state != nil && there.state != nil }
            let id = try await host.start("ask Which color?")
            guard case .transcript = try await phone.perform(.openTranscript(id)) else { Issue.record("No transcript"); return }
            try await host.wait("both to see the question") { [here, there].allSatisfy { $0.state?.agents.first?.state == .waiting } }
            _ = try await phone.perform(.reply(id, .text("Blue"), requestID: host.agent(id).request?.id))
            try await host.wait("both to see the end") { [here, there].allSatisfy { $0.state?.agents.first?.state == .finished } }
            try await host.wait("the last words") { there.transcripts[id]?.contains { $0.kind == .assistant(text: "You chose Blue") } == true }
            #expect(here.transcripts.isEmpty)
            #expect(here.state?.agents == host.engine.state.agents)
            #expect(here.states == 1)

            _ = try await phone.perform(.closeTranscript(id))
            let seen = there.transcripts[id]?.count
            try await host.say(id, "say More")
            try await host.wait("the next turn") { there.state?.agents.first?.outcome == "More" }
            #expect(there.transcripts[id]?.count == seen)
            here.leave(); there.leave()
            try await host.wait("both to be forgotten") { host.engine.feeds.isEmpty }
        }
    }

    @Test func otherDevicesMayNotTouchTheMacsSettingsAndAreNamed() async throws {
        try await withHost(TestHost()) { host in
            let phone = host.engine.client(deviceName: "Sam’s iPhone")
            for command in [HostCommand.saveSettings(HostSettings(allowsDevices: true)), .signInToJira(site: "s", email: "e", token: "t"), .signOutOfJira] {
                await #expect(throws: HostError("That can only be changed on Test Mac itself.")) { _ = try await phone.perform(command) }
            }
            #expect(!host.engine.state.settings.allowsDevices)
            guard case .agent(let id) = try await phone.perform(.startAgent(title: "Tidy up", AgentPlan(prompt: "slow", projectPath: host.project, usesWorktree: false))) else { return }
            #expect(host.agent(id).reason == .person(device: "Sam’s iPhone"))
            try await host.wait("the tool") { host.agent(id).activity == "Running the tests" }
            _ = try await phone.perform(.reply(id, .text("say x"), requestID: nil))
            _ = try await phone.perform(.interrupt(id))
            try await host.wait(id, .stopped)
            _ = try await phone.perform(.retitle(id, "Tidier"))
            _ = try await phone.perform(.saveTrigger(Trigger(name: "T", when: .jira(query: "x"), then: .notify(text: "x"))))
            #expect(host.engine.state.recent.map(\.text).reversed() == [
                "Sam’s iPhone started Tidy up", "Sam’s iPhone wrote to Tidy up", "Sam’s iPhone stopped Tidy up",
                "Sam’s iPhone renamed Tidy up to Tidier", "Sam’s iPhone added “T”",
            ])
            #expect(host.agent(id).activity == "Stopped by Sam’s iPhone")
        }
    }

    @Test func aViewerThatNeverReadsCostsLittle() async throws {
        try await withHost(TestHost()) { host in
            let stream = await host.client.updates()
            let feed = try #require(host.engine.feeds.values.first)
            var reader = stream.makeAsyncIterator()
            guard case .state? = await reader.next() else { Issue.record("No state first"); return }
            var agent = Agent(title: "A", reason: .person(device: nil), state: .working, activity: "", projectPath: "/")
            for i in 0..<1000 {
                agent.activity = "\(i)"
                host.engine.publish(.agent(agent))
            }
            #expect(feed.pendingCount < 5)
            for i in 0..<5000 { host.engine.record(.fired, "\(i)") }
            #expect(feed.pendingCount <= Feed.limit)
            // Too much happened to tell one by one, so it gets the whole picture again.
            guard case .state(let state)? = await reader.next() else { Issue.record("No fresh state"); return }
            #expect(state.agents.map(\.activity) == ["999"] && state.recent.first?.text == "4999")
        }
    }

    @Test func aStreamThatIsJustDroppedIsForgotten() async throws {
        try await withHost(TestHost()) { host in
            for await _ in await host.client.updates() { break }
            try await host.wait("the viewer to be forgotten") { host.engine.feeds.isEmpty }
        }
    }

    @Test func quittingTellsViewers() async throws {
        let host = try TestHost()
        let viewer = Watcher(host.client)
        try await host.wait("it to connect") { viewer.state != nil }
        await host.engine.shutdown()
        try await host.wait("the end") { viewer.isOver }
        #expect(host.watcher.isStopped)
        await #expect(throws: HostError.self) { try await host.start("say Hi") }
        await host.close()
    }

    @Test func aLongConversationStaysQuick() async throws {
        let before = try TestHost()
        let id = try await before.start("say Hello")
        try await before.wait(id, .finished)
        let text = String(repeating: "All work and no play. ", count: 40)
        for i in 0..<5000 { try before.session(id).transcript.put(TranscriptItem(id: "\(i)", kind: .assistant(text: "\(i) \(text)"))) }
        try await withHost(before.restarted()) { host in
            let start = ContinuousClock.now
            guard case .transcript(let items) = try await host.client.perform(.openTranscript(id)) else { return }
            #expect(items.count == 5002)
            #expect(items.last?.id == "4999")
            #expect(ContinuousClock.now - start < .seconds(30))
            let viewer = Watcher(host.client)
            try await host.wait("it to connect") { viewer.state != nil }
            try await host.say(id, "say More")
            try await host.wait("the news") { viewer.transcripts[id]?.contains { $0.kind == .assistant(text: "More") } == true }
            // Only what is new is sent.
            #expect(viewer.transcripts[id]?.count == 2)
            _ = viewer
        }
    }

    @Test func loadingAPartFollowsTheConversationToo() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("say Hello")
            try await host.wait(id, .finished)
            let viewer = Watcher(host.client)
            try await host.wait("it to connect") { viewer.state != nil }
            guard case .transcriptPart(let part) = try await host.client.perform(.loadTranscriptPart(id, since: nil, before: nil)) else { Issue.record("No part"); return }
            #expect(try await part.entries.map(\.item) == host.transcript(id) && part.rest == 0)
            try await host.say(id, "say More")
            try await host.wait("the news") { viewer.transcripts[id]?.contains { $0.kind == .assistant(text: "More") } == true }
        }
    }

    @Test func aHugeReplyArrivesWhole() async throws {
        try await withHost(TestHost()) { host in
            let viewer = Watcher(host.client)
            let id = try await host.start("big 60000")
            _ = try await host.client.perform(.openTranscript(id))
            try await host.wait(id, .finished)
            try await host.wait("the text") {
                viewer.transcripts[id]?.contains { if case .assistant(let text) = $0.kind { text.count == 60_000 } else { false } } == true
            }
            #expect(host.agent(id).activity.count < 200)
        }
    }
}
#endif
