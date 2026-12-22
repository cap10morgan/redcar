import Foundation
import Network
@testable import RedcarLink
import RedcarModel
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct PairingTests {
    let mac = DeviceIdentity(), phone = DeviceIdentity()
    let trust = TrustStore(file: nil)
    let info = HostInfo(id: UUID(), name: "Studio", appVersion: "1.0")

    func host(_ identity: DeviceIdentity? = nil, timing: Pairing.Timing = .init(), confirm: @escaping ConfirmCode) async throws -> (PairingHost, NWEndpoint) {
        let host = PairingHost(identity: identity ?? mac, trust: trust, info: info, timing: timing, reach: { (4242, ["studio.example.ts.net"]) }, confirm: confirm)
        return (host, local(try await host.start(ports: [], advertised: false, loopbackOnly: true)))
    }

    func pair(_ endpoint: NWEndpoint, as identity: DeviceIdentity? = nil, named name: String = "Phone", timing: Pairing.Timing = .init(), confirm: @escaping ConfirmCode = { _, _ in true }) async throws -> TrustStore.Mac {
        try await PairingClient(identity: identity ?? phone, name: name, timing: timing).pair(with: endpoint, confirm: confirm)
    }

    /// Like a person who never decides, but whose question can be taken away.
    static let undecided: ConfirmCode = { _, _ in
        try? await Task.sleep(for: .seconds(60))
        return false
    }

    @Test func aConnectedMacIsNotPairedWithAgain() async throws {
        let asked = Log<String>()
        let (host, endpoint) = try await host { code, _ in asked.add(code); return true }
        defer { host.stop() }
        let client = PairingClient(identity: phone, name: "Phone", connected: [mac.fingerprint.id])
        let error = await failure { try await client.pair(with: endpoint) { code, _ in asked.add(code); return true } }
        #expect(error == .alreadyConnected(mac.fingerprint.id))
        #expect(asked.all.isEmpty && trust.devices.isEmpty)
    }

    @Test func bothEndsShowTheSameCodeAndPinEachOther() async throws {
        let hostSaw = Log<[String]>(), phoneSaw = Log<[String]>()
        let (host, endpoint) = try await host { hostSaw.add([$0, $1]); return true }
        let paired = try await pair(endpoint, named: "Sam’s \u{202E}Phone\u{0007}\n") { phoneSaw.add([$0, $1]); return true }
        let device = try await host.outcome()

        #expect(hostSaw.all.count == 1 && hostSaw.all.first?.first == phoneSaw.all.first?.first)
        #expect(hostSaw.all.first?.first?.wholeMatch(of: /[0-9]{6}/) != nil)
        #expect(hostSaw.all.first?.last == "Sam’s Phone" && phoneSaw.all.first?.last == "Studio")
        #expect(paired.key == mac.fingerprint && paired.port == 4242 && paired.knownAddresses == ["studio.example.ts.net"])
        #expect(device.key == phone.fingerprint)
        #expect(trust.devices.map(\.key) == [phone.fingerprint])
        #expect(await failure { try await pair(endpoint) } != nil, "the listener is gone after one success")
    }

    @Test(arguments: [(false, true), (true, false)])
    func nothingIsPairedUnlessBothAgree(hostSays: Bool, phoneSays: Bool) async throws {
        let (host, endpoint) = try await host { _, _ in hostSays }
        let error = await failure { try await pair(endpoint) { _, _ in phoneSays } }
        #expect(error == (phoneSays ? .declinedThere : .declinedHere))
        #expect(trust.devices.isEmpty)
        host.stop()
    }

    @Test func aManInTheMiddleMakesTheCodesDiffer() async throws {
        // He pairs with each end under his own key, saying yes to everything.
        let middle = DeviceIdentity(), hostCodes = Log<String>(), phoneCodes = Log<String>()
        let (host, realEndpoint) = try await host { code, _ in hostCodes.add(code); return false }
        let fake = PairingHost(identity: middle, trust: TrustStore(file: nil), info: info, timing: .init()) { _, _ in true }
        let fakeEndpoint = local(try await fake.start(ports: [], advertised: false, loopbackOnly: true))
        let upstream = Task { await failure { try await pair(realEndpoint, as: middle) } }
        let victim = await failure { try await pair(fakeEndpoint) { code, _ in phoneCodes.add(code); return false } }
        #expect(victim == .declinedHere)
        #expect(await upstream.value == .declinedThere)
        #expect(hostCodes.all.count == 1 && phoneCodes.all.count == 1 && hostCodes.all != phoneCodes.all)
        #expect(trust.devices.isEmpty)
        host.stop()
        fake.stop()
    }

    /// A host made by hand, to break the rules with.
    func rogueHost(_ behave: @escaping @Sendable (LinkChannel, DeviceIdentity) async throws -> Void) async throws -> (Listening, NWEndpoint) {
        let rogue = DeviceIdentity(), queue = DispatchQueue(label: "test.rogue")
        let listening = try await Listening.start(ports: [], announcement: nil, loopbackOnly: true, queue: queue, parameters: { try LinkTLS.parameters(identity: rogue, queue: queue) { _ in true } }, accept: { connection in
            Task {
                guard let channel = try? await LinkChannel.open(connection, on: DispatchQueue(label: "test.rogue.connection"), timeout: .seconds(10)) else { return }
                try? await behave(channel, rogue)
            }
        }, failed: { _ in })
        return (listening, local(listening.port))
    }

    @Test func aHostThatChangesItsNonceIsCaught() async throws {
        let asked = Log<String>()
        let (listening, endpoint) = try await rogueHost { channel, me in
            _ = try await channel.receivePairing()
            try await channel.send(.offer(name: "Studio", commitment: Pairing.commitment(host: me.fingerprint, device: channel.peer, hostNonce: Pairing.newNonce())))
            _ = try await channel.receivePairing()
            try await channel.send(.nonce(Pairing.newNonce()))
        }
        #expect(await failure { try await pair(endpoint) { code, _ in asked.add(code); return true } } == .cheated)
        #expect(asked.all.isEmpty, "nobody is asked to compare a steered code")
        listening.stop()
    }

    @Test func aHostCantSkipThePersonAtThePhone() async throws {
        let (listening, endpoint) = try await rogueHost { channel, me in
            let nonce = Pairing.newNonce()
            _ = try await channel.receivePairing()
            try await channel.send(.offer(name: "Studio", commitment: Pairing.commitment(host: me.fingerprint, device: channel.peer, hostNonce: nonce)))
            _ = try await channel.receivePairing()
            for message in [Pairing.Message.nonce(nonce), .answer(true), .done(appVersion: "", port: 1, addresses: [])] { try await channel.send(message) }
        }
        #expect(await failure { try await pair(endpoint, confirm: Self.undecided) } == .cheated)
        listening.stop()
    }

    @Test func silentConnectionsNeitherBlockNorCount() async throws {
        let (host, endpoint) = try await host { _, _ in true }
        let queue = DispatchQueue(label: "test.silent")
        // Some never start TLS. Some prove a key and then say nothing.
        let silent = (0..<12).map { _ in NWConnection(to: endpoint, using: .tcp) }
        for connection in silent { connection.start(queue: queue) }
        var quiet: [LinkChannel] = []
        for _ in 0..<PairingHost.maxAttempts + 2 {
            let parameters = try LinkTLS.parameters(identity: DeviceIdentity(), queue: queue) { _ in true }
            quiet.append(try await LinkChannel.open(NWConnection(to: endpoint, using: parameters), on: queue, timeout: .seconds(10)))
        }
        #expect(try await pair(endpoint).key == mac.fingerprint)
        #expect(try await host.outcome().key == phone.fingerprint)
        for connection in silent { connection.cancel() }
        for channel in quiet { channel.close() }
    }

    @Test func pairingEndsAfterFiveCodes() async throws {
        let codes = Log<String>()
        let (host, endpoint) = try await host { code, _ in codes.add(code); return false }
        for _ in 0..<PairingHost.maxAttempts + 2 { _ = await failure { try await pair(endpoint) } }
        #expect(codes.all.count == PairingHost.maxAttempts)
        #expect(await failure { try await host.outcome() } == .tooManyAttempts)
    }

    @Test func aSecondDeviceIsToldToWait() async throws {
        let asked = Log<String>()
        let (host, endpoint) = try await host { asked.add($0); return await Self.undecided($0, $1) }
        let first = Task { try await pair(endpoint) }
        await eventually("the first code is up") { asked.all.count == 1 }
        #expect(await failure { try await pair(endpoint, as: DeviceIdentity()) } == .busy)
        #expect(asked.all.count == 1)
        host.stop()
        #expect(await failure { try await first.value } != nil)
    }

    @Test func givingUpOnThePhoneClearsTheMacAtOnce() async throws {
        let up = Mutex(false), asked = Log<String>()
        let (host, endpoint) = try await host { code, name in
            asked.add(code)
            up.withLock { $0 = true }
            defer { up.withLock { $0 = false } }
            return await Self.undecided(code, name)
        }
        // First while its own question is up, then after saying yes.
        let agree: ConfirmCode = { _, _ in true }
        for confirm in [Self.undecided, agree] {
            let before = asked.all.count
            let pairing = Task { try await pair(endpoint, confirm: confirm) }
            await eventually("the Mac asks") { asked.all.count == before + 1 }
            let start = ContinuousClock.now
            pairing.cancel()
            await #expect(throws: CancellationError.self) { try await pairing.value }
            await eventually("the question goes away") { !up.withLock { $0 } }
            #expect(start.duration(to: .now) < .seconds(10))
        }
        host.stop()
    }

    @Test func stoppingTheMacEndsThePhonesQuestion() async throws {
        let asked = Log<String>()
        let (host, endpoint) = try await host(confirm: Self.undecided)
        let pairing = Task { try await pair(endpoint) { asked.add($0); return await Self.undecided($0, $1) } }
        await eventually("the phone asks") { !asked.all.isEmpty }
        host.stop()
        #expect(await failure { try await pairing.value } != nil)
        await #expect(throws: CancellationError.self) { try await host.outcome() }
        #expect(trust.devices.isEmpty)
    }

    @Test func nobodyAnsweringTimesOut() async throws {
        let (host, endpoint) = try await host(timing: .init(comparing: .milliseconds(300)), confirm: Self.undecided)
        #expect(await failure { try await pair(endpoint, confirm: Self.undecided) } != nil)
        host.stop()
    }

    @Test func aMacCantPairWithItself() async throws {
        let (host, endpoint) = try await host { _, _ in true }
        #expect(await failure { try await pair(endpoint, as: mac) } == .thisIsMe)
        host.stop()
    }

    @Test func codesCoverEverything() {
        let a = DeviceIdentity().fingerprint, b = DeviceIdentity().fingerprint, n = Pairing.newNonce(), m = Pairing.newNonce()
        func code(_ host: Fingerprint, _ device: Fingerprint, _ hostNonce: Data, _ deviceNonce: Data, _ hostName: String, _ deviceName: String) -> String {
            Pairing.code(host: host, device: device, hostNonce: hostNonce, deviceNonce: deviceNonce, hostName: hostName, deviceName: deviceName)
        }
        let codes = [code(a, b, n, m, "x", "y"), code(b, a, n, m, "x", "y"), code(a, b, m, n, "x", "y"), code(a, b, n, m, "xy", ""), code(a, b, n, m, "", "xy"), code(a, b, n, m, "x", "z")]
        #expect(Set(codes).count >= 5)  // Two of six may meet by chance, once in 60,000 runs.
        let many = Set((0..<1000).map { _ in code(a, b, Pairing.newNonce(), m, "x", "y") })
        #expect(many.count > 980 && many.allSatisfy { $0.count == 6 })
    }
}
