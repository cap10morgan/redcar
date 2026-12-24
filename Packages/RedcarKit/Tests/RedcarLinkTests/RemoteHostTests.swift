import Foundation
import Network
@testable import RedcarLink
import RedcarModel
import Synchronization
import Testing

/// Using a Mac from elsewhere, on good and bad networks.
@Suite(.timeLimit(.minutes(1)))
struct RemoteHostTests {
    @Test func twoDevicesSeeEachOthersChanges() async throws {
        let demo = DemoHost()
        let host = try await TestHost(demo).start()
        let phone = await host.remote(host.newDevice("Phone")), pad = await host.remote(host.newDevice("Pad"))
        let onPhone = Viewer(phone), onPad = Viewer(pad), onMac = Viewer(demo)
        await eventually("all have the state") { onPhone.state != nil && onPad.state != nil && onMac.state != nil }
        #expect(Set(host.served.all) == ["Phone", "Pad"])
        #expect(onPhone.state?.host.id == host.identity.fingerprint.id, "known by its key, not by what it says")

        guard case .agent(let started) = try await phone.perform(.startAgent(title: "From the phone", AgentPlan(prompt: "Hello", projectPath: "/tmp"))) else { return #expect(Bool(false)) }
        await eventually("the iPad and the Mac see it") { onPad.title(started) == "From the phone" && onMac.title(started) == "From the phone" }
        _ = try await pad.perform(.retitle(started, "Renamed on the iPad"))
        await eventually("the phone and the Mac see that") { onPhone.title(started) == "Renamed on the iPad" && onMac.title(started) == "Renamed on the iPad" }
        _ = try await demo.perform(.stop(started))
        await eventually("both see what the Mac does") { [onPhone, onPad].allSatisfy { $0.state?.agents.first { $0.id == started }?.state == .stopped } }
        #expect(onPhone.state?.agents == onPad.state?.agents)

        guard case .transcript(let items) = try await pad.perform(.openTranscript(started)) else { return #expect(Bool(false)) }
        #expect(items.count == 1)
        let error = await #expect(throws: HostError.self) { try await phone.perform(.stop(UUID())) }
        #expect(error?.message == "That agent is gone.", "the host's own words arrive")
        await phone.stop()
        await pad.stop()
        await eventually("stopping ends the streams") { onPhone.isOver && onPad.isOver }
    }

    @Test func comesBackWithAFreshState() async throws {
        let demo = DemoHost(), trust = TrustStore(file: nil), identity = DeviceIdentity(), device = DeviceIdentity()
        trust.allow(.init(key: device.fingerprint, name: "Phone"))
        let first = try await TestHost(demo, identity: identity, trust: trust).start()
        let port = first.port.withLock { $0 }
        let remote = RemoteHost(identity: device, key: identity.fingerprint, name: "Studio", timing: .fast, routes: { [local(port)] })
        let states = Log<RemoteHost.Connection>()
        let watching = Task { for await state in await remote.connections() { states.add(state) } }
        await remote.start()
        let viewer = Viewer(remote)
        await eventually("it connects") { viewer.states == 1 }

        first.server.stop()
        await eventually("it notices") { if case .lost = states.all.last { true } else { false } }
        _ = try await demo.perform(.retitle(DemoHost.reviewAgent, "Changed meanwhile"))
        let second = try await TestHost(demo, identity: identity, trust: trust).start(on: port)
        await eventually("it is up to date again") { viewer.states == 2 && viewer.title(DemoHost.reviewAgent) == "Changed meanwhile" }
        #expect(states.all.first == .connecting && states.all.last == .connected)
        await remote.stop()
        await watching.value
        second.server.stop()
    }

    @Test func aBrokenConnectionNeverRunsACommandTwice() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let proxy = try Proxy(to: host.endpoint)
        let remote = await host.remote(host.newDevice(), via: try await proxy.start())
        let answer = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        proxy.cut()
        await eventually("the device is back") { host.served.all.count == 2 }
        await counting.open()
        #expect(try await answer.value == .done, "the answer arrives over the new connection")
        #expect(await counting.performed == [.writeSummaryNow])
        await remote.stop()
        proxy.stop()
    }

    @Test func aCommandThatNeverGetsThroughIsGivenUp() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let proxy = try Proxy(to: host.endpoint)
        let remote = await host.remote(host.newDevice(), via: try await proxy.start())
        let answer = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        for connection in 1...3 {
            await eventually("connection \(connection) is up") { await remote.connection == .connected && host.served.all.count == connection }
            proxy.cut()
        }
        let error = await #expect(throws: UnconfirmedError.self) { try await answer.value }
        #expect(error?.message.contains("Check whether this went through") == true)
        #expect(await counting.performed.count == 1)
        await counting.open()
        await remote.stop()
        proxy.stop()
    }

    @Test func aCommandSentAgainGetsItsFirstAnswer() async throws {
        let host = try await TestHost().start()
        let device = host.newDevice(), id = UUID()
        var agents: [HostResult] = []
        for _ in 0..<2 {
            let channel = try await host.raw(device)
            for _ in 0..<2 {
                try await channel.send(.command(id, .startAgent(title: "Once", AgentPlan(prompt: "Go", projectPath: "/tmp"))))
                guard case .result(_, let result) = try await channel.answer(to: id) else { return #expect(Bool(false)) }
                agents.append(result)
            }
            channel.close()
        }
        #expect(agents.count == 4 && Set(agents).count == 1)
        // Another device's id means nothing here, even if it is the same.
        let other = try await host.raw(host.newDevice("Pad"))
        try await other.send(.command(id, .startAgent(title: "Mine", AgentPlan(prompt: "Go", projectPath: "/tmp"))))
        guard case .result(_, let result) = try await other.answer(to: id) else { return #expect(Bool(false)) }
        #expect(!agents.contains(result))
        other.close()
    }

    @Test func aLostConnectionFailsCommandsInWords() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        var timing = RemoteHost.Timing.fast
        timing.grace = .milliseconds(300)
        let remote = await host.remote(host.newDevice(), timing: timing)
        await eventually("it connects") { await remote.connection == .connected }
        let running = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        host.server.stop()
        let uncertain = await #expect(throws: UnconfirmedError.self) { try await running.value }
        #expect(uncertain?.message.contains("Check whether this went through") == true)
        let unsent = await #expect(throws: HostError.self) { try await remote.perform(.writeSummaryNow) }
        #expect(unsent?.message.contains("Not connected to Studio") == true)
        await remote.stop()
        await #expect(throws: HostError.self) { try await remote.perform(.writeSummaryNow) }
        await counting.open()
    }

    @Test func whatBecameOfACommandIsKnownOnceTheMacIsBack() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let proxy = try Proxy(to: host.endpoint), way = try await proxy.start(), isUp = Mutex(true)
        var timing = RemoteHost.Timing.fast
        timing.grace = .milliseconds(300)
        let remote = RemoteHost(identity: host.newDevice(), key: host.identity.fingerprint, name: "Studio", timing: timing, routes: { isUp.withLock { $0 } ? [way] : [] })
        await remote.start()
        await eventually("it connects") { await remote.connection == .connected }
        let running = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        isUp.withLock { $0 = false }
        proxy.cut()
        let error = try #require(await #expect(throws: UnconfirmedError.self) { try await running.value })
        let outcome = Task { try await error.outcome() }
        // Longer than a command waits otherwise.
        try await Task.sleep(for: .seconds(1))
        await counting.open()
        isUp.withLock { $0 = true }
        await remote.nudge()
        #expect(try await outcome.value == .done)
        #expect(try await error.outcome() == .done, "asked again")
        #expect(await counting.performed.count == 1)
        await remote.stop()
        proxy.stop()
    }

    @Test func aDeviceRemovedInTheMiddleDoesNotSayThatNothingWasDone() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start(), device = host.newDevice()
        let remote = await host.remote(device)
        await eventually("it connects") { await remote.connection == .connected }
        let running = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        host.server.remove(device.fingerprint.id)
        let error = await #expect(throws: UnconfirmedError.self) { try await running.value }
        #expect(error?.message.contains("no longer allows this device") == true && error?.message.contains("Check whether this went through") == true)
        await remote.stop()
        await counting.open()
    }

    @Test func everyOutageGetsItsFullTime() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let proxy = try Proxy(to: host.endpoint), way = try await proxy.start()
        var timing = RemoteHost.Timing.fast
        timing.grace = .seconds(3)
        let isUp = Mutex(false)
        let remote = RemoteHost(identity: host.newDevice(), key: host.identity.fingerprint, name: "Studio", timing: timing, routes: { isUp.withLock { $0 } ? [way] : [] })
        await remote.start()
        // Asked for before there is a connection, answered during the second one: the time that
        // ran out while the first was up must not count against it.
        let answer = Task { try await remote.perform(.writeSummaryNow) }
        try await Task.sleep(for: .milliseconds(200))
        isUp.withLock { $0 = true }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        try await Task.sleep(for: .milliseconds(1500))
        isUp.withLock { $0 = false }
        proxy.cut()
        try await Task.sleep(for: .milliseconds(1800))
        isUp.withLock { $0 = true }
        await eventually("the device is back") { host.served.all.count == 2 }
        await counting.open()
        #expect(try await answer.value == .done)
        await remote.stop()
        proxy.stop()
    }

    @Test func aHostThatRestartedIsNotAskedToRepeatItself() async throws {
        let counting = CountingHost(), trust = TrustStore(file: nil), identity = DeviceIdentity(), device = DeviceIdentity()
        trust.allow(.init(key: device.fingerprint, name: "Phone"))
        let first = try await TestHost(counting, identity: identity, trust: trust).start()
        let port = first.port.withLock { $0 }
        let remote = RemoteHost(identity: device, key: identity.fingerprint, name: "Studio", timing: .fast, routes: { [local(port)] })
        await remote.start()
        let running = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        first.server.stop()
        let second = try await TestHost(counting, identity: identity, trust: trust).start(on: port)
        let error = await #expect(throws: UnconfirmedError.self) { try await running.value }
        #expect(error?.message.contains("Check whether this went through") == true)
        #expect(await counting.performed.count == 1)
        // It won't ever know, and says so rather than do it again.
        await #expect(throws: UnconfirmedError.self) { try await error?.outcome() }
        #expect(await counting.performed.count == 1)
        await remote.stop()
        await #expect(throws: UnconfirmedError.self) { try await error?.outcome() }
        await counting.open()
        second.server.stop()
    }

    @Test func aCancelledCallerReturnsAtOnceAndTheHostStops() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let remote = await host.remote(host.newDevice())
        let caller = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 }
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        await eventually("the host stopped") { await counting.cancelled == 1 }
        #expect(try await remote.perform(.listSlashCommands(folder: "")) != .done, "the connection is fine")
        await remote.stop()
    }

    @Test func cancellingWithoutAConnectionReturnsToo() async throws {
        let remote = RemoteHost(identity: DeviceIdentity(), key: DeviceIdentity().fingerprint, name: "Studio", timing: .fast, routes: { [] })
        await remote.start()
        let caller = Task { try await remote.perform(.writeSummaryNow) }
        try await Task.sleep(for: .milliseconds(50))
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        await remote.stop()
    }

    @Test func manyCommandsAtOnceEachGetTheirOwnAnswer() async throws {
        let host = try await TestHost().start()
        let remote = await host.remote(host.newDevice())
        let ids = try await withThrowingTaskGroup(of: (Int, HostResult, HostResult).self) { group in
            for i in 0..<30 {
                group.addTask {
                    let started = try await remote.perform(.startAgent(title: "\(i)", AgentPlan(prompt: String(repeating: "x", count: 20_000), projectPath: "/tmp")))
                    let files = try await remote.perform(.searchFiles(folder: "", query: i.isMultiple(of: 2) ? "README" : "Cart"))
                    return (i, started, files)
                }
            }
            var ids = Set<HostResult>()
            for try await (i, started, files) in group {
                ids.insert(started)
                #expect((files == .files(["README.md"])) == i.isMultiple(of: 2))
            }
            return ids
        }
        #expect(ids.count == 30)
        let viewer = Viewer(remote)
        await eventually("all are there") { (viewer.state?.agents.filter { $0.prompted }.count ?? 0) == 30 }
        await remote.stop()
    }

    @Test func commandsArriveInTheOrderTheyWereGiven() async throws {
        let host = try await TestHost().start()
        let channel = try await host.raw(host.newDevice())
        var last = UUID()
        for i in 0..<60 {
            last = UUID()
            try await channel.send(.command(last, .retitle(DemoHost.reviewAgent, "\(i)")))
            if i % 20 == 19 { _ = try await channel.answer(to: last) }
        }
        let check = UUID()
        try await channel.send(.command(check, .openTranscript(DemoHost.reviewAgent)))
        _ = try await channel.answer(to: check)
        let viewer = Viewer(await host.remote(host.newDevice("Pad")))
        await eventually("the last one won") { viewer.title(DemoHost.reviewAgent) == "59" }
        channel.close()
    }

    @Test func aSlowDeviceGetsTheLatestStateNotTheWholeHistory() async throws {
        let demo = DemoHost()
        let host = try await TestHost(demo).start()
        let slow = try await host.raw(host.newDevice("Slow"))
        let fast = Viewer(await host.remote(host.newDevice("Fast")))
        await eventually("the other device is there") { fast.state != nil }
        // It doesn't read while a lot happens.
        let long = String(repeating: "x", count: 10_000), count = 2_000
        for i in 1...count { _ = try await demo.perform(.retitle(DemoHost.reviewAgent, "\(i) \(long)")) }
        await eventually("a slow device doesn't hold up others") { fast.title(DemoHost.reviewAgent)?.hasPrefix("\(count) ") == true }

        var frames = 0, states = 0, state: HostState?
        while state?.agents.first(where: { $0.id == DemoHost.reviewAgent })?.title.hasPrefix("\(count) ") != true {
            guard case .update(let update) = try Wire.decode(HostMessage.self, from: await withDeadline(.seconds(20)) { try await slow.receive() }) else { continue }
            frames += 1
            if case .state(let new) = update { state = new; states += 1 } else { state?.apply(update) }
        }
        #expect(states >= 2 && frames < count, "\(frames) frames, \(states) whole states")
        slow.close()
    }

    @Test func aConnectionThatGoesSilentIsReplaced() async throws {
        let host = try await TestHost().start()
        let proxy = try Proxy(to: host.endpoint)
        var timing = RemoteHost.Timing.fast
        timing.probe = .milliseconds(500)
        let remote = await host.remote(host.newDevice(), via: try await proxy.start(), timing: timing)
        let viewer = Viewer(remote)
        await eventually("it connects") { viewer.states == 1 }
        proxy.swallow(true)
        await remote.nudge()
        proxy.swallow(false)
        await eventually("it connects again") { viewer.states == 2 }
        await eventually("the host keeps one connection per device") { host.server.connectedDevices.count == 1 }
        await remote.stop()
        proxy.stop()
    }

    @Test func aLongUploadOnASlowConnectionIsNotMistakenForSilence() async throws {
        let host = try await TestHost().start()
        let proxy = try Proxy(to: host.endpoint, delay: .milliseconds(25))
        var timing = RemoteHost.Timing.fast
        timing.ping = .milliseconds(200)
        timing.silence = .seconds(3)
        let remote = await host.remote(host.newDevice(), via: try await proxy.start(), timing: timing)
        await eventually("it connects") { await remote.connection == .connected }
        let start = ContinuousClock.now
        let photo = Data(count: 8 * 1024 * 1024)
        _ = try await remote.perform(.startAgent(title: "Photo", AgentPlan(prompt: "Look", projectPath: "/tmp"), images: [photo]))
        #expect(start.duration(to: .now) > timing.silence, "or this shows nothing")
        #expect(host.served.all.count == 1, "over one connection")
        await remote.stop()
        proxy.stop()
    }

    /// The last of a large message is still on its way when the system has taken it.
    @Test func theEndOfASlowUploadGetsTheTimeItNeeds() async throws {
        let host = try await TestHost().start()
        let proxy = try Proxy(to: host.endpoint, delay: .milliseconds(20))
        let channel = try await host.raw(host.newDevice(), via: try await proxy.start())
        let command = DeviceMessage.command(UUID(), .startAgent(title: "Photo", AgentPlan(prompt: "Look", projectPath: "/tmp"), images: [Data(count: 4 * 1024 * 1024)]))
        let frame = try Wire.encode(command), start = ContinuousClock.now
        try await channel.send(frame)
        let taken = start.duration(to: .now)
        #expect(taken > .milliseconds(500), "or this shows nothing")
        #expect(start.duration(to: channel.silentSince) > taken * 1.25)
        channel.close()

        // Small ones are gone at once, whether anybody is there or not.
        let other = try await host.raw(host.newDevice())
        try await other.send(Wire.encode(DeviceMessage.ping))
        #expect(other.silentSince <= .now)
        other.close()
        proxy.stop()
    }

    @Test func aRefusalFromSomeoneElseIsNotBelieved() async throws {
        // Answers the first bytes with the alert a refusing Mac sends, only in the clear.
        let queue = DispatchQueue(label: "test.forger"), ready = Promise<UInt16>()
        let forger = try NWListener(using: { let p = NWParameters.tcp; p.requiredInterfaceType = .loopback; return p }())
        forger.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                connection.send(content: Data([0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x2E]), completion: .idempotent)
            }
        }
        forger.stateUpdateHandler = { [weak forger] in if case .ready = $0 { ready.finish(.success(forger?.port?.rawValue ?? 0)) } }
        forger.start(queue: queue)
        let route = local(try await ready.value())
        let remote = RemoteHost(identity: DeviceIdentity(), key: DeviceIdentity().fingerprint, name: "Studio", timing: .fast, routes: { [route] })
        await remote.start()
        await eventually("it gives up on that") { if case .lost = await remote.connection { true } else { false } }
        await remote.stop()
        forger.cancel()
    }

    @Test func theBestWayInWinsAndDeadOnesDontHoldItUp() async throws {
        let host = try await TestHost().start(), stranger = try await TestHost().start()
        let device = host.newDevice()
        let queue = DispatchQueue(label: "test.deaf")
        // Accepts and never answers.
        let deaf = try NWListener(using: { let p = NWParameters.tcp; p.requiredInterfaceType = .loopback; return p }())
        let ready = Promise<UInt16>()
        deaf.newConnectionHandler = { $0.start(queue: queue) }
        deaf.stateUpdateHandler = { [weak deaf] in if case .ready = $0 { ready.finish(.success(deaf?.port?.rawValue ?? 0)) } }
        deaf.start(queue: queue)
        let routes = [local(try await ready.value()), stranger.endpoint, host.endpoint]
        let remote = RemoteHost(identity: device, key: host.identity.fingerprint, name: "Studio", timing: .fast, routes: { routes })
        await remote.start()
        let viewer = Viewer(remote)
        await eventually("it gets through", within: .seconds(9)) { viewer.state != nil }
        #expect(stranger.served.all.isEmpty)
        await remote.stop()
        deaf.cancel()
    }

    @Test func goingToTheBackgroundLetsACommandFinish() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let remote = await host.remote(host.newDevice())
        let viewer = Viewer(remote)
        let answer = Task { try await remote.perform(.writeSummaryNow) }
        await eventually("the host is at it") { await counting.performed.count == 1 && viewer.states == 1 }
        async let suspended: Void = remote.suspend()
        await counting.open()
        #expect(try await answer.value == .done)
        await suspended
        await eventually("it let go") { host.server.connectedDevices.isEmpty }
        #expect(await remote.connection == .connecting)
        await remote.resume()
        await eventually("it is back") { viewer.states == 2 }
        await remote.stop()
    }
}

private extension Agent {
    var prompted: Bool { Int(title) != nil }
}
