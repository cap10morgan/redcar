import Foundation
@testable import RedcarLink
import RedcarModel
import Security
import Testing

struct StoreTests {
    @Test func aKeyInAFileIsKeptAndPrivate() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "redcar-key-\(UUID().uuidString)/device-key")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = try FileIdentityStore(file: file).identity()
        #expect(try FileIdentityStore(file: file).identity().fingerprint == first.fingerprint)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func theCertificateIsValidAndCarriesTheKey() throws {
        let identity = DeviceIdentity()
        let certificate = try #require(SecCertificateCreateWithData(nil, try identity.certificateDER() as CFData))
        let key = try #require(SecCertificateCopyKey(certificate).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? })
        #expect(Fingerprint(publicKey: key) == identity.fingerprint)
        #expect(try DeviceIdentity(rawKey: identity.rawKey).fingerprint == identity.fingerprint)
    }

    @Test func theKeychainKeepsOneKey() throws {
        let store = KeychainIdentityStore(service: "redcar-test-\(UUID().uuidString)")
        defer { store.delete() }
        let first = try store.identity()
        #expect(try store.identity().fingerprint == first.fingerprint)
    }

    @Test func trustSurvivesARestart() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "redcar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json"), phone = DeviceIdentity().fingerprint, mac = DeviceIdentity().fingerprint
        let store = TrustStore(file: file)
        store.allow(.init(key: phone, name: "Phone"))
        store.saw(phone, at: Date(timeIntervalSince1970: 1000))
        store.save(.init(key: mac, name: "Studio", address: "studio"))
        store.updateMac(mac.id) { $0.knownAddresses = ["100.64.0.1"] }
        #expect(store.problem == nil)

        let again = TrustStore(file: file)
        #expect(again.devices == [.init(key: phone, name: "Phone", lastSeen: Date(timeIntervalSince1970: 1000))])
        #expect(again.mac(mac.id)?.knownAddresses == ["100.64.0.1"])
        again.disallow(phone)
        again.forgetMac(mac.id)
        again.updateMac(mac.id) { $0.name = "Back" }
        #expect(TrustStore(file: file).devices.isEmpty && TrustStore(file: file).macs.isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    /// A list of made-up devices as Redcar 1.0 saved it. Never write it anew: people have files like this.
    @Test func whatRedcar1SavedIsStillRead() throws {
        let saved = try #require(Bundle.module.url(forResource: "devices", withExtension: "json", subdirectory: "Fixtures/saved/1.0"))
        let file = FileManager.default.temporaryDirectory.appending(path: "redcar-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.copyItem(at: saved, to: file)
        let store = TrustStore(file: file), keys = ["Sam’s iPhone", "Sam’s iPad", "Studio", "Laptop"].map { Fingerprint(publicKey: Data($0.utf8)) }
        let date = Date(timeIntervalSince1970: 1_797_840_000)
        #expect(store.problem == nil && store.fallbackPort == 50123)
        #expect(store.devices == [.init(key: keys[0], name: "Sam’s iPhone", lastSeen: date), .init(key: keys[1], name: "Sam’s iPad")])
        #expect(store.macs == [
            .init(key: keys[2], name: "Studio", address: "studio.example.com", knownAddresses: ["studio.tailnet.example.com", "100.64.0.1"], port: 50124, lastSeen: date + 600),
            .init(key: keys[3], name: "Laptop"),
        ])
    }

    @Test func aMacIsKnownByEveryAddressItHas() {
        let mac = TrustStore.Mac(key: DeviceIdentity().fingerprint, name: "Studio", address: "192.168.1.20", knownAddresses: ["studio.example.ts.net", "100.64.0.1"])
        #expect(mac.isAt("192.168.1.20") && mac.isAt("Studio.example.ts.net") && mac.isAt("100.64.0.1"))
        #expect(!mac.isAt("studio") && !mac.isAt("100.64.0.10"))
    }

    @Test func aDamagedFileTrustsNobodyAndIsKept() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "redcar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "devices.json")
        try Data("{\"devices\": 7".utf8).write(to: file)
        let store = TrustStore(file: file)
        #expect(store.devices.isEmpty && store.problem != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }

    @Test func aChangeThatCantBeSavedStillCountsAndIsReported() {
        let store = TrustStore(file: URL(filePath: "/dev/null/devices.json"))
        let phone = DeviceIdentity().fingerprint
        store.allow(.init(key: phone, name: "Phone"))
        store.disallow(phone)
        #expect(store.devices.isEmpty && store.problem != nil)
    }

    @Test(arguments: [
        ("studio", "studio"), (" Studio.example.ts.net. ", "Studio.example.ts.net"), ("100.64.0.1", "100.64.0.1"),
        ("studio:4000", "studio:4000"), ("http://100.64.0.1:47471/", "100.64.0.1:47471"), ("mac-mini_2.local", "mac-mini_2.local"),
    ])
    func understandsAddresses(typed: String, meant: String) {
        #expect(MacAddress(typed)?.description == meant)
    }

    @Test(arguments: ["", "  ", ":47471", "studio:", "studio:0", "studio:99999", "studio:x", "a b", "fd7a::1", "[::1]:80", "100.64.0", "300.1.1.1", "1234", "a/b", "a..b", "me@studio"])
    func refusesWhatIsNoAddress(typed: String) {
        #expect(MacAddress(typed) == nil)
    }

    @Test func triesEachKnownPlaceOnceAndSkipsNonsense() {
        let mac = TrustStore.Mac(key: DeviceIdentity().fingerprint, name: "Studio", address: "studio", knownAddresses: ["studio.example.ts.net", "studio", "100.64.0.1", "fe80::1"], port: 4000)
        #expect(mac.places.map(\.description) == ["studio:4000", "studio.example.ts.net:4000", "100.64.0.1:4000"])
    }

    @Test func namesFromStrangersAreCleaned() {
        #expect(Pairing.displayName("  a\u{200B}b\nc\u{202E}  ") == "abc")
        #expect(Pairing.displayName("\u{200B} \n") == "Unnamed device")
        #expect(Pairing.displayName(String(repeating: "x", count: 500)).count == 40)
    }
}

struct OutboxTests {
    func state() -> HostState { DemoHost.sampleState() }

    func drain(_ box: Outbox) async throws -> [HostMessage] {
        try box.answer(.pong)
        var all: [HostMessage] = []
        while let frame = try await box.next() {
            let message = try Wire.decode(HostMessage.self, from: frame)
            all.append(message)
            // Answers overtake a whole state that is due, so look once more after the mark.
            if case .pong = message { break }
        }
        return all
    }

    @Test func keepsOrderWhenThereIsRoom() async throws {
        let box = Outbox()
        let start = state()
        try box.send(.state(start))
        for i in 0..<50 { try box.send(.activity(.init(kind: .problem, text: "\(i)"))) }
        var seen = HostState(host: start.host)
        for message in try await drain(box) { if case .update(let update) = message { seen.apply(update) } }
        #expect(seen.recent.prefix(50).map(\.text) == (0..<50).reversed().map(String.init))
    }

    @Test func aLongBacklogBecomesOneWholeState() async throws {
        let box = Outbox(limits: .init(updates: 10, bytes: 10_000_000))
        let answered = UUID()
        var expected = state()
        try box.send(.state(expected))
        for i in 0..<100 {
            let update = HostUpdate.activity(.init(kind: .problem, text: "\(i)"))
            expected.apply(update)
            try box.send(update)
            if i == 50 { try box.answer(.result(answered, .done)) }
        }
        guard case .result(answered, .done)? = try await box.next().map({ try Wire.decode(HostMessage.self, from: $0) }) else { return #expect(Bool(false), "answers are never dropped") }
        guard case .update(.state(let whole))? = try await box.next().map({ try Wire.decode(HostMessage.self, from: $0) }) else { return #expect(Bool(false), "then the whole state") }
        #expect(whole == expected)
        // And then it goes on as usual, repeating nothing.
        try box.send(.agentRemoved(answered))
        guard case .update(.agentRemoved(answered))? = try await box.next().map({ try Wire.decode(HostMessage.self, from: $0) }) else { return #expect(Bool(false)) }
    }

    @Test func boundsBytesToo() async throws {
        let box = Outbox(limits: .init(updates: 1000, bytes: 50_000))
        try box.send(.state(state()))
        for i in 0..<100 { try box.send(.transcript(DemoHost.reviewAgent, [.init(id: "\(i)", kind: .assistant(text: String(repeating: "x", count: 5_000)))])) }
        #expect(try await drain(box).count == 1, "only the mark: the rest waits as one state")
    }

    @Test func closingEndsTheSender() async throws {
        let box = Outbox()
        let sender = Task { try await box.next() }
        box.close()
        #expect(try await sender.value == nil)
    }

    @Test func strangeNumbersSurvive() throws {
        var agent = state().agents[0]
        agent.costUSD = .nan
        agent.contextUsed = .infinity
        let back = try Wire.decode(HostUpdate.self, from: Wire.encode(HostUpdate.agent(agent)))
        guard case .agent(let same) = back else { return #expect(Bool(false)) }
        #expect(same.costUSD?.isNaN == true && same.contextUsed == .infinity)
    }
}
