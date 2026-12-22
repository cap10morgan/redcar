import Foundation
@testable import RedcarLink
import RedcarModel
import Synchronization
import Testing

/// Uses the real network, and so needs a Mac that lets the tests on it. Off by default.
///
///     REDCAR_NETWORK_TESTS=1 swift test --filter NetworkTests
///
/// Set REDCAR_OWN_ADDRESSES to names or addresses of this same Mac, separated by commas, to check
/// that each one works, for example its Tailscale address.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["REDCAR_NETWORK_TESTS"] != nil), .serialized, .timeLimit(.minutes(1)))
struct NetworkTests {
    let mac = DeviceIdentity(), phone = DeviceIdentity(), trust = TrustStore(file: nil), phoneTrust = TrustStore(file: nil)
    let info = HostInfo(id: UUID(), name: "Redcar test \(Int.random(in: 1000...9999))", appVersion: "1.0")

    func server() -> LinkServer {
        let demo = DemoHost()
        return LinkServer(identity: mac, trust: trust, info: info, client: { _ in demo })
    }

    @Test func findsPairsAndConnectsByBonjour() async throws {
        let server = server()
        let port = try await server.start(ports: [], advertised: true, loopbackOnly: false)
        let host = PairingHost(identity: mac, trust: trust, info: info, reach: { (port, []) }, confirm: { _, _ in true })
        _ = try await host.start(ports: [], advertised: true, loopbackOnly: false)
        let findings = Mutex(MacFinder.Findings()), ownFindings = Mutex(MacFinder.Findings())
        let finder = MacFinder(own: phone.fingerprint) { new in findings.withLock { $0 = new } }
        let ownFinder = MacFinder(own: mac.fingerprint) { new in ownFindings.withLock { $0 = new } }
        finder.start()
        ownFinder.start()
        await eventually("it is found and takes new devices") { findings.withLock { $0.macs.first { $0.id == mac.fingerprint.id }?.acceptsPairing == true } }
        let found = try await PairingClient(identity: phone, name: "Phone").pair(with: mac.fingerprint.id, foundBy: finder) { _, _ in true }
        _ = try await host.outcome()
        phoneTrust.save(found)
        let remote = RemoteHost(identity: phone, mac: found, trust: phoneTrust, finder: finder)
        await remote.start()
        await eventually("it connects") { await remote.connection == .connected }
        await eventually("it no longer takes new devices") { findings.withLock { $0.macs.first { $0.id == mac.fingerprint.id }?.acceptsPairing == false } }
        #expect(!ownFindings.withLock { $0.macs.contains { $0.id == mac.fingerprint.id } }, "a Mac doesn't list itself")
        await remote.stop()
        server.stop()
        await eventually("it disappears") { findings.withLock { !$0.macs.contains { $0.id == mac.fingerprint.id } } }
        finder.stop()
        ownFinder.stop()
    }

    @Test func connectsByAddressAlone() async throws {
        let server = server()
        let port = try await server.start(ports: [], advertised: false, loopbackOnly: false)
        trust.allow(.init(key: phone.fingerprint, name: "Phone"))
        let addresses = (ProcessInfo.processInfo.environment["REDCAR_OWN_ADDRESSES"] ?? "127.0.0.1").split(separator: ",").map(String.init)
        for (i, address) in addresses.enumerated() {
            let known = TrustStore.Mac(key: mac.fingerprint, name: "Studio", address: address, port: port)
            phoneTrust.save(known)
            let remote = RemoteHost(identity: phone, mac: known, trust: phoneTrust, finder: MacFinder(own: nil) { _ in })
            await remote.start()
            await eventually("address \(i + 1) works") { await remote.connection == .connected }
            await remote.stop()
        }
        server.stop()
    }
}
