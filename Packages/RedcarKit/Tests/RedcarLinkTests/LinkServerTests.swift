import Foundation
import Network
@testable import RedcarLink
import RedcarModel
import Security
import Testing

/// Who gets in, and what someone who shouldn't can do.
@Suite(.timeLimit(.minutes(1)))
struct LinkServerTests {
    @Test func anUnpairedDeviceIsRefusedAndToldSo() async throws {
        let host = try await TestHost().start()
        let remote = await host.remote(DeviceIdentity())
        await eventually("it learns that it isn't allowed") {
            if case .notAllowed(let words) = await remote.connection { words.contains("no longer allows this device") } else { false }
        }
        let error = await #expect(throws: HostError.self) { try await remote.perform(.writeSummaryNow) }
        #expect(error?.message.contains("Pair again") == true)
        #expect(host.served.all.isEmpty)
        await remote.stop()
    }

    /// Opens a connection with TLS settings no Redcar would use and tries to read from it.
    func tryToRead(from host: TestHost, _ configure: (sec_protocol_options_t) -> Void) async -> LinkError? {
        let tls = NWProtocolTLS.Options(), queue = DispatchQueue(label: "test.tls")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, queue)
        configure(tls.securityProtocolOptions)
        let connection = NWConnection(to: host.endpoint, using: NWParameters(tls: tls))
        return await failure {
            let channel = try await LinkChannel.open(connection, on: queue, timeout: .seconds(10))
            defer { channel.close() }
            return try await withDeadline(.seconds(10)) { try await channel.receive() }
        }
    }

    @Test func aDeviceWithoutACertificateIsRefused() async throws {
        let host = try await TestHost().start()
        #expect(await tryToRead(from: host) { sec_protocol_options_set_min_tls_protocol_version($0, .TLSv13) } != nil)
        #expect(host.served.all.isEmpty && host.server.connectedDevices.isEmpty)
    }

    @Test func olderTLSIsRefusedEvenWithAPairedKey() async throws {
        let host = try await TestHost().start()
        let identity = try host.newDevice().tlsIdentity()
        #expect(await tryToRead(from: host) {
            sec_protocol_options_set_local_identity($0, identity)
            sec_protocol_options_set_min_tls_protocol_version($0, .TLSv12)
            sec_protocol_options_set_max_tls_protocol_version($0, .TLSv12)
        } != nil)
        // The same key gets in with TLS 1.3, so it was the version that kept it out.
        #expect(await tryToRead(from: host) {
            sec_protocol_options_set_local_identity($0, identity)
            sec_protocol_options_set_min_tls_protocol_version($0, .TLSv13)
        } == nil)
    }

    @Test func aDeviceWontTalkToTheWrongMac() async throws {
        let host = try await TestHost().start()
        let device = host.newDevice()
        let remote = RemoteHost(identity: device, key: DeviceIdentity().fingerprint, name: "Studio", timing: .fast, routes: { [endpoint = host.endpoint] in [endpoint] })
        await remote.start()
        await eventually("it notices") {
            if case .lost(let words) = await remote.connection { words.contains("Something else answered") } else { false }
        }
        #expect(host.served.all.isEmpty)
        await remote.stop()
    }

    @Test func removingADeviceCutsItOffAtOnce() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let phone = host.newDevice("Phone"), pad = host.newDevice("Pad")
        let phoneRemote = await host.remote(phone), padRemote = await host.remote(pad)
        let phoneViewer = Viewer(phoneRemote), padViewer = Viewer(padRemote)
        await eventually("both are connected") { phoneViewer.state != nil && padViewer.state != nil }
        #expect(host.server.connectedDevices == [phone.fingerprint.id, pad.fingerprint.id])
        let running = Task { try await phoneRemote.perform(.writeSummaryNow) }
        await eventually("the phone's command runs") { await counting.performed.contains(.writeSummaryNow) }

        host.server.remove(phone.fingerprint.id)
        #expect(host.server.connectedDevices == [pad.fingerprint.id])
        await eventually("the phone knows") { if case .notAllowed = await phoneRemote.connection { true } else { false } }
        await #expect(throws: UnconfirmedError.self) { try await running.value }
        await eventually("what it had started is stopped") { await counting.cancelled == 1 }

        // Nobody else noticed: the listener and the other device carry on.
        _ = try await padRemote.perform(.retitle(DemoHost.reviewAgent, "Still here"))
        await eventually("the other device is served") { padViewer.title(DemoHost.reviewAgent) == "Still here" }
        #expect(phoneViewer.title(DemoHost.reviewAgent) != "Still here" && padViewer.states == 1)
        await phoneRemote.stop()
        await padRemote.stop()
    }

    @Test func aDeviceAddedLaterGetsIn() async throws {
        let host = try await TestHost().start()
        let device = DeviceIdentity()
        #expect(await failure { try await host.raw(device) } != nil)
        host.trust.allow(.init(key: device.fingerprint, name: "Phone"))
        try await host.raw(device).close()
    }

    @Test func onlyTheMacItselfMayChangeItsSettings() async throws {
        let counting = CountingHost()
        let host = try await TestHost(counting).start()
        let device = host.newDevice()
        let commands: [HostCommand] = [.saveSettings(.init(allowsDevices: true)), .signOutOfJira, .signInToJira(site: "a", email: "b", token: "c")]
        let channel = try await host.raw(device)
        for command in commands {
            let id = UUID()
            try await channel.send(.command(id, command))
            guard case .failure(_, let words) = try await channel.answer(to: id) else { return #expect(Bool(false), "refused by the host") }
            #expect(words == "Only Studio itself can change this.")
        }
        channel.close()
        let remote = await host.remote(device)
        for command in commands { await #expect(throws: HostError.self) { try await remote.perform(command) } }
        #expect(await counting.performed.isEmpty)
        await remote.stop()
    }

    @Test(arguments: [
        Data([0xFF, 0xFF, 0xFF, 0xFF]),
        Data([0x01, 0x00, 0x00, 0x01]),
        Data([0, 0, 0, 0]),
        Data([0, 0, 0, 5]) + Data("hello".utf8),
        Data([0, 0, 0, 2]) + Data("{}".utf8),
    ])
    func garbageEndsOnlyItsOwnConnection(bytes: Data) async throws {
        let host = try await TestHost().start()
        let bad = try await host.raw(host.newDevice()), good = try await host.raw(host.newDevice())
        try await bad.sendRaw(bytes)
        #expect(await failure { try await withDeadline(.seconds(10)) { while true { _ = try await bad.receive() } } } != .timedOut)
        let id = UUID()
        try await good.send(.command(id, .searchFiles(folder: "", query: "README")))
        guard case .result(_, .files(let files)) = try await good.answer(to: id) else { return #expect(Bool(false)) }
        #expect(files == ["README.md"])
        good.close()
    }

    @Test func aBigFrameArrivesWhole() async throws {
        let host = try await TestHost().start()
        let channel = try await host.raw(host.newDevice())
        let id = UUID(), long = String(repeating: "é", count: 2_000_000)
        try await channel.send(.command(id, .searchFiles(folder: long, query: "README")))
        guard case .result = try await channel.answer(to: id) else { return #expect(Bool(false)) }
        await #expect(throws: LinkError.frameTooLarge) { try await channel.send(Data(count: LinkChannel.maxFrame + 1)) }
        channel.close()
    }

    @Test func strangersHoldingSocketsOpenDontKeepDevicesOut() async throws {
        let host = try await TestHost().start()
        let device = host.newDevice(), queue = DispatchQueue(label: "test.idle")
        let before = try await host.raw(device)
        let idle = (0..<80).map { _ in NWConnection(to: host.endpoint, using: .tcp) }
        for connection in idle { connection.start(queue: queue) }
        try await host.raw(host.newDevice()).close()
        let id = UUID()
        try await before.send(.command(id, .listSlashCommands(folder: "")))
        _ = try await before.answer(to: id)
        for connection in idle { connection.cancel() }
        before.close()
    }

    @Test func versionsThatDontFitSayWhoHasToUpdate() async throws {
        let host = try await TestHost().start()
        for (version, words) in [(Version(version: 0, oldest: 0), "Update Redcar on this device"), (Version(version: 9, oldest: 9), "Update Redcar there")] {
            let host = try await TestHost(version: words.contains("this device") ? Version(version: 5, oldest: 5) : Version()).start()
            let device = host.newDevice(), remote = await host.remote(device, version: version)
            await eventually("it says who has to update") {
                if case .lost(let said) = await remote.connection { said.contains(words) } else { false }
            }
            let error = await #expect(throws: HostError.self) { try await remote.perform(.writeSummaryNow) }
            #expect(error?.message.contains(words) == true)
            #expect(host.served.all.isEmpty)
            // The Mac says the same from its side.
            let there = words.contains("this device") ? "Phone has an older Redcar. Update Redcar there." : "Phone has a newer Redcar. Update Redcar on this device."
            await eventually("the Mac says who has to update") { host.server.outdated == there }
            await remote.stop()
            // Until the device has been updated.
            let updated = await host.remote(device, version: words.contains("this device") ? Version(version: 5, oldest: 5) : Version())
            await eventually("it connects") { await updated.connection == .connected }
            #expect(host.server.outdated == nil)
            await updated.stop()
        }
        // A device that goes ahead anyway is turned away by the host.
        let rude = try await host.raw(host.newDevice(), begins: false)
        _ = try await rude.receive()
        try await rude.send(Wire.encode(Version(version: 9, oldest: 9)))
        #expect(await failure { try await withDeadline(.seconds(10)) { try await rude.receive() } } == .closed)
        #expect(host.served.all.isEmpty)
    }

    @Test func whatADeviceWasShownOutlivesTheConnection() async throws {
        let clients = DeviceClients { _ in PlanHost() }
        let identity = DeviceIdentity(), trust = TrustStore(file: nil), phone = DeviceIdentity(), pad = DeviceIdentity()
        trust.allow(.init(key: phone.fingerprint, name: "Phone"))
        trust.allow(.init(key: pad.fingerprint, name: "Pad"))
        let server = LinkServer(identity: identity, trust: trust, info: HostInfo(id: UUID(), name: "Studio", appVersion: "1.0"), limits: .init()) { clients[$0] }
        defer { server.stop() }
        let route = local(try await server.start(ports: [], advertised: false, loopbackOnly: true))
        func connect(_ device: DeviceIdentity) async -> RemoteHost {
            let remote = RemoteHost(identity: device, key: identity.fingerprint, name: "Studio", timing: .fast, routes: { [route] })
            await remote.start()
            return remote
        }
        let agent = UUID(), first = await connect(phone)
        _ = try await first.perform(.loadShipPlan(agent))
        await first.stop()
        let second = await connect(phone), other = await connect(pad)
        #expect(try await second.perform(.push(agent)) == .done)
        await #expect(throws: HostError.self) { try await other.perform(.push(agent)) }
        await second.stop()
        await other.stop()
    }

    @Test func aTakenPortIsNoticedAndAnotherOneUsed() async throws {
        let first = try await TestHost().start(), second = TestHost()
        let port = first.port.withLock { $0 }
        try await second.start(on: port)
        #expect(second.port.withLock { $0 } != port)
        // But a server that restarts gets its own port back.
        try await first.start(on: port)
        #expect(first.port.withLock { $0 } == port)
    }

    @Test func stoppingEndsEveryConnection() async throws {
        let host = try await TestHost().start()
        let channel = try await host.raw(host.newDevice())
        host.server.stop()
        #expect(await failure { try await withDeadline(.seconds(10)) { while true { _ = try await channel.receive() } } } != .timedOut)
        #expect(await failure { try await host.raw(host.newDevice()) } != nil)
    }
}

/// Pushes only what it has shown, as the engine does for each of its clients.
private actor PlanHost: HostClient {
    private var shown: Set<Agent.ID> = []

    func updates() -> AsyncStream<HostUpdate> { AsyncStream { $0.yield(.state(DemoHost.sampleState())) } }

    func perform(_ command: HostCommand) throws -> HostResult {
        switch command {
        case .loadShipPlan(let id):
            shown.insert(id)
            return .shipPlan(ShipPlan())
        case .push(let id) where !shown.contains(id): throw HostError("Look at what would be sent first.")
        default: return .done
        }
    }
}
