import Foundation
import Network
import Observation
import RedcarLink
import RedcarModel
import Synchronization
#if os(macOS)
import AppKit
import RedcarEngine
#else
import UIKit
#endif

/// Connects this device to others. Fills `DevicesModel`, adds a `HostModel` for every paired Mac,
/// and on a Mac lets paired devices in. Create one, keep it, and call `start` once.
@MainActor
@Observable
final class LinkController {
    /// Whether this Mac takes new devices right now. It stops by itself after pairing one.
    private(set) var isAcceptingDevices = false

    @ObservationIgnored private let identityStore: any IdentityStore
    @ObservationIgnored private let trust: TrustStore
    @ObservationIgnored private var app: AppModel?
    @ObservationIgnored private var devices: DevicesModel?
    @ObservationIgnored private var info: HostInfo?
    @ObservationIgnored private var identity: DeviceIdentity?

    // Other Macs
    @ObservationIgnored private var finder: MacFinder?
    @ObservationIgnored private var findings = MacFinder.Findings()
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var remotes: [UUID: Remote] = [:]
    @ObservationIgnored private var pairing: (id: UUID, task: Task<Void, Never>, decision: Decision, name: String)?

    // This Mac
    @ObservationIgnored private var server: LinkServer?
    @ObservationIgnored private var serving: Task<Void, Never>?
    @ObservationIgnored private var serverProblem: String?
    @ObservationIgnored private var pairingHost: PairingHost?
    @ObservationIgnored private var pairingPort: UInt16?
    @ObservationIgnored private var question: (id: UUID, decision: Decision)?
    @ObservationIgnored private var places = Places()
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    @ObservationIgnored private let network = NWPathMonitor()

    private struct Remote {
        var host: RemoteHost
        var watching: Task<Void, Never>
        /// The Mac turned this device away, so it has to be paired again.
        var isRefused = false
    }

    init(identityStore: any IdentityStore = KeychainIdentityStore(), file: URL) {
        self.identityStore = identityStore
        trust = TrustStore(file: file)
    }

    /// - Parameters:
    ///   - localClient: Makes a client of this Mac's engine for a device with the given name. Nil
    ///     on iPhone and iPad, which are never hosts.
    ///   - info: This device. Its name is what the other side shows when pairing.
    func start(app: AppModel, devices: DevicesModel, localClient: (@Sendable (String?) -> any HostClient)?, info: HostInfo) {
        guard self.app == nil else { return }
        self.app = app
        self.devices = devices
        self.info = info
        devices.setLookingForMacs = { [weak self] in self?.setLookingForMacs($0) }
        devices.setAcceptingDevices = { [weak self] in self?.setAcceptingDevices($0) }
        devices.pair = { [weak self] in self?.pair(with: $0) }
        devices.pairWithAddress = { [weak self] in self?.pair(withAddress: $0) }
        devices.confirmCode = { [weak self] in self?.confirmCode() }
        devices.cancelPairing = { [weak self] in self?.cancelPairing() }
        devices.forgetMac = { [weak self] in self?.forget($0) }
        devices.answerIncoming = { [weak self] in self?.answerIncoming($0) }
        devices.removeDevice = { [weak self] in self?.remove($0) }
        getIdentity(localClient)
    }

    /// The Keychain may ask the person first. That must not freeze the app, and if they say no,
    /// it happens again only when they choose to.
    private func getIdentity(_ localClient: (@Sendable (String?) -> any HostClient)?) {
        serverProblem = nil
        devices?.tryAgain = nil
        refresh()
        let tryAgain = { [weak self] in _ = self?.getIdentity(localClient) }
        Task {
            do {
                let store = identityStore
                identity = try await Task.detached { try store.identity() }.value
            } catch {
                serverProblem = (error as? LinkError)?.words(for: info?.name ?? "") ?? error.localizedDescription
                devices?.tryAgain = tryAgain
                return refresh()
            }
            begin(localClient)
        }
    }

    private func begin(_ localClient: (@Sendable (String?) -> any HostClient)?) {
        guard let identity, let info else { return }
        finder = MacFinder(own: identity.fingerprint) { [weak self] findings in
            Task { @MainActor in self?.found(findings) }
        }
        for mac in trust.macs { connect(to: mac) }
        updateLooking()
        if let localClient {
            let clients = DeviceClients(make: localClient)
            server = LinkServer(identity: identity, trust: trust, info: info, onEvent: { [weak self] event in
                Task { @MainActor in self?.happened(event) }
            }, client: { clients[$0] })
            followSettings()
        }
        network.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
        network.start(queue: DispatchQueue(label: "redcar.network"))
        followLifecycle()
    }

    /// Brings `DevicesModel` in line with what is known here.
    private func refresh() {
        guard let devices else { return }
        devices.macs = trust.macs.map { .init(id: $0.id, name: $0.name, address: $0.address ?? $0.knownAddresses.first) }
        devices.found = findings.macs.map { mac in
            .init(id: mac.id.uuidString, name: mac.name, isPaired: remotes[mac.id].map { !$0.isRefused } ?? false, acceptsPairing: mac.acceptsPairing)
        }
        let connected = server?.connectedDevices ?? []
        devices.allowed = trust.devices.map { .init(id: $0.id, name: $0.name, lastSeen: $0.lastSeen, isConnected: connected.contains($0.id)) }
        // Someone who types an address needs the port only if it isn't the usual one.
        let port = pairingPort.flatMap { $0 == LinkPort.pairing ? nil : $0 }
        devices.addresses = places.all.map { MacAddress(host: $0, port: port).description }
        devices.isAcceptingDevices = isAcceptingDevices
        let hidden = server?.isHidden == true ? "Redcar can’t be found by other devices yet. Allow it under System Settings › Privacy & Security › Local Network, or connect by address." : nil
        devices.problem = serverProblem ?? trust.problem ?? hidden ?? findings.problem
    }

    // MARK: Other Macs

    /// Call with true while the Devices screen is visible, and with false when it goes away. A
    /// Mac that has never been paired with another one doesn't search the network otherwise.
    func setLookingForMacs(_ on: Bool) {
        isLooking = on
        updateLooking()
    }

    @ObservationIgnored private var finderIsOn = false

    private func updateLooking() {
        #if os(macOS)
        let wanted = isLooking || !trust.macs.isEmpty
        #else
        let wanted = UIApplication.shared.applicationState != .background
        #endif
        guard let finder, wanted != finderIsOn else { return }
        finderIsOn = wanted
        if wanted { finder.start() } else { finder.stop() }
    }

    private func found(_ new: MacFinder.Findings) {
        let old = Set(findings.macs.map(\.id))
        findings = new
        for mac in new.macs where !old.contains(mac.id) {
            if let remote = remotes[mac.id]?.host { Task { await remote.nudge() } }
        }
        refresh()
    }

    private func connect(to mac: TrustStore.Mac) {
        guard let identity, let finder, let app else { return }
        let remote = RemoteHost(identity: identity, mac: mac, trust: trust, finder: finder)
        let model = HostModel(info: HostInfo(id: mac.id, name: mac.name, appVersion: ""), isLocal: false, client: remote)
        let watching = Task { [weak self, weak model] in
            await remote.start()
            for await connection in await remote.connections() {
                guard let self, let model else { return }
                switch connection {
                case .connecting: model.connection = .connecting
                case .connected: model.connection = .connected
                case .lost(let why): model.connection = .lost(why)
                case .notAllowed(let why): model.connection = .notAllowed(why)
                }
                if case .notAllowed = connection { self.remotes[mac.id]?.isRefused = true } else { self.remotes[mac.id]?.isRefused = false }
                self.refresh()
            }
        }
        remotes[mac.id] = Remote(host: remote, watching: watching)
        app.add(model)
    }

    private func disconnect(_ id: UUID) {
        guard let remote = remotes.removeValue(forKey: id) else { return }
        remote.watching.cancel()
        Task { await remote.host.stop() }
        app?.remove(id)
    }

    private func forget(_ id: UUID) {
        disconnect(id)
        trust.forgetMac(id)
        updateLooking()
        refresh()
    }

    private func networkChanged() {
        nudgeAll()
        refreshPlaces()
    }

    private func nudgeAll() {
        for remote in remotes.values { Task { await remote.host.nudge() } }
    }

    // MARK: Pairing with a Mac

    private func pair(with mac: DevicesModel.FoundMac) {
        guard let id = UUID(uuidString: mac.id), let finder else { return }
        startPairing(with: mac.name) { try await $0.pair(with: id, foundBy: finder, confirm: $1) }
    }

    private func pair(withAddress typed: String) {
        guard let address = MacAddress(typed) else {
            devices?.pairing = .failed("That isn’t a name or address Redcar can use. Try the Mac’s name, or an address like 100.64.0.1.")
            return
        }
        // A port may lead to another person's Redcar on the same Mac.
        if address.port == nil, let mac = connectedMacs.first(where: { $0.isAt(address.host) }) { return alreadyConnected(to: mac.id) }
        startPairing(with: address.host) { try await $0.pair(with: address, confirm: $1) }
    }

    private var connectedMacs: [TrustStore.Mac] { trust.macs.filter { app?.host($0.id)?.connection == .connected } }

    private func alreadyConnected(to id: UUID) {
        devices?.address = ""
        devices?.pairing = .alreadyConnected(name: trust.mac(id)?.name ?? "That Mac")
    }

    private func startPairing(with name: String, _ work: @escaping @Sendable (PairingClient, @escaping ConfirmCode) async throws -> TrustStore.Mac) {
        pairing?.task.cancel()
        guard let identity, let info, let devices else {
            devices?.pairing = .failed(devices?.problem ?? "Redcar is still starting. Try again in a moment.")
            return
        }
        let id = UUID(), decision = Decision()
        devices.pairing = .connecting(name: name)
        let confirm: ConfirmCode = { [weak self] code, macName in
            await self?.show(code, from: macName, for: id)
            return await decision.value()
        }
        let client = PairingClient(identity: identity, name: info.name, connected: Set(connectedMacs.map(\.id)))
        let task = Task { [weak self] in
            do {
                let mac = try await work(client, confirm)
                self?.paired(with: mac, id)
            } catch { self?.pairingFailed(error, with: name, id) }
        }
        pairing = (id, task, decision, name)
    }

    private func show(_ code: String, from name: String, for id: UUID) {
        guard pairing?.id == id else { return }
        pairing?.name = name
        devices?.pairing = .compare(name: name, code: code)
    }

    private func confirmCode() {
        guard let pairing, case .compare = devices?.pairing else { return }
        devices?.pairing = .waitingForMac(name: pairing.name)
        pairing.decision.decide(true)
    }

    private func cancelPairing() {
        pairing?.task.cancel()
        pairing = nil
        devices?.pairing = nil
    }

    private func paired(with mac: TrustStore.Mac, _ id: UUID) {
        // Both people have said yes by now, so this counts even if the sheet was just closed.
        disconnect(mac.id)
        trust.save(mac)
        connect(to: mac)
        updateLooking()
        refresh()
        guard pairing?.id == id else { return }
        pairing = nil
        devices?.pairing = nil
        if mac.address != nil { devices?.address = "" }
    }

    private func pairingFailed(_ error: any Error, with name: String, _ id: UUID) {
        guard let current = pairing, current.id == id else { return }
        pairing = nil
        if case .alreadyConnected(let mac) = error as? LinkError { return alreadyConnected(to: mac) }
        devices?.pairing = .failed((error as? LinkError ?? .closed).pairingWords(for: current.name))
    }

    // MARK: This Mac's devices

    /// Call with true when a person chooses to add a device, or while a screen says that this Mac
    /// can be paired with, and with false when that ends. Only then do strangers get to talk to
    /// this Mac at all. Does nothing but report a problem while devices aren't allowed.
    func setAcceptingDevices(_ on: Bool) {
        guard on else { return stopAccepting() }
        guard !isAcceptingDevices, let identity, let info, let server else { return }
        guard app?.localHost?.state.settings.allowsDevices == true else {
            serverProblem = "Turn on “Let my other devices connect” first."
            return refresh()
        }
        serverProblem = nil
        isAcceptingDevices = true
        refresh()
        let places = places
        let host = PairingHost(identity: identity, trust: trust, info: info, reach: { (server.port ?? LinkPort.link, places.away) }, confirm: { [weak self] code, name in
            let id = UUID(), decision = Decision()
            await self?.ask(id, name: name, code: code, decision)
            let answer = await decision.value()
            await self?.stopAsking(id)
            return answer
        })
        pairingHost = host
        Task { [weak self] in
            var problem: String?
            do {
                let port = try await host.start()
                self?.nowAccepting(host, on: port)
                _ = try await host.outcome()
            } catch let error as LinkError {
                problem = error == .tooManyAttempts ? error.words(for: info.name) : "This Mac couldn’t start pairing. Try again."
            } catch is CancellationError {
            } catch { problem = "This Mac couldn’t start pairing: \(error.localizedDescription)" }
            self?.doneAccepting(host, problem)
        }
    }

    private func nowAccepting(_ host: PairingHost, on port: UInt16) {
        guard pairingHost === host else { return }
        pairingPort = port
        refresh()
    }

    private func doneAccepting(_ host: PairingHost, _ problem: String?) {
        guard pairingHost === host else { return }
        pairingHost = nil
        pairingPort = nil
        isAcceptingDevices = false
        serverProblem = problem
        refresh()
    }

    private func stopAccepting() {
        guard let host = pairingHost else { return }
        host.stop()
        doneAccepting(host, serverProblem)
    }

    private func ask(_ id: UUID, name: String, code: String, _ decision: Decision) {
        question = (id, decision)
        devices?.incoming = .init(id: id, name: name, code: code)
    }

    private func stopAsking(_ id: UUID) {
        guard question?.id == id else { return }
        question = nil
        devices?.incoming = nil
    }

    private func answerIncoming(_ approve: Bool) {
        guard let question else { return }
        question.decision.decide(approve)
        stopAsking(question.id)
    }

    private func remove(_ id: UUID) {
        server?.remove(id)
        refresh()
    }

    private func happened(_ event: LinkServer.Event) {
        if case .problem(let problem) = event { serverProblem = problem }
        refresh()
    }

    /// Runs the server exactly while the Mac's settings allow devices.
    private func followSettings() {
        Task { [weak self] in
            let changes = Observations { [weak self] in self?.app?.localHost?.state.settings.allowsDevices ?? false }
            var last = false
            for await allows in changes where allows != last {
                last = allows
                self?.serve(allows)
            }
        }
    }

    private func serve(_ on: Bool) {
        serving?.cancel()
        serving = nil
        serverProblem = nil
        guard on, let server else {
            stopAccepting()
            server?.stop()
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            places = Places()
            return refresh()
        }
        // A napping app would leave devices waiting. The Mac may still go to sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Other devices can connect")
        serving = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    _ = try await server.start()
                    self?.serverProblem = nil
                    self?.refresh()
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.serverProblem = "Redcar can’t accept connections right now. It keeps trying."
                    self?.refresh()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
        refreshPlaces()
        refresh()
    }

    private func refreshPlaces() {
        #if os(macOS)
        guard serving != nil else { return }
        Task { [weak self] in
            let new = await Places.current()
            guard let self, self.serving != nil else { return }
            self.places = new
            self.server?.setAddresses(new.away)
            self.refresh()
        }
        #endif
    }

    // MARK: Coming and going

    private func followLifecycle() {
        #if os(macOS)
        observe(NSWorkspace.didWakeNotification, from: NSWorkspace.shared.notificationCenter) { $0.nudgeAll() }
        #else
        observe(UIApplication.didEnterBackgroundNotification, from: .default) { $0.wentToBackground() }
        observe(UIApplication.willEnterForegroundNotification, from: .default) { $0.cameToForeground() }
        #endif
    }

    private func observe(_ name: Notification.Name, from center: NotificationCenter, _ body: @escaping @MainActor (LinkController) -> Void) {
        Task { [weak self] in
            for await _ in center.notifications(named: name).map({ _ in () }) {
                guard let self else { return }
                body(self)
            }
        }
    }

    #if os(iOS)
    private func wentToBackground() {
        if let pairing {
            // iOS would cut the connection soon anyway, without telling either side.
            pairing.task.cancel()
            self.pairing = nil
            devices?.pairing = .failed("Pairing stopped because you left Redcar. Try again.")
        }
        updateLooking()
        // An answer that was just sent gets a few seconds to arrive.
        let hosts = remotes.values.map(\.host)
        var token = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard token != .invalid else { return }
            UIApplication.shared.endBackgroundTask(token)
            token = .invalid
        }
        token = UIApplication.shared.beginBackgroundTask(withName: "Finish sending") { end() }
        Task {
            await withTaskGroup(of: Void.self) { group in for host in hosts { group.addTask { await host.suspend() } } }
            end()
        }
    }

    private func cameToForeground() {
        finderIsOn = false
        updateLooking()
        for remote in remotes.values { Task { await remote.host.resume() } }
    }
    #endif
}

/// Where this Mac can be reached.
private struct Places: Sendable {
    /// On its own network.
    var home: [String] = []
    /// From anywhere, through Tailscale.
    var away: [String] = []
    var all: [String] { away + home }

    #if os(macOS)
    static func current() async -> Places {
        var places = Places()
        for address in ownAddresses() {
            if isTailscale(address) { places.away.append(address) } else { places.home.append(address) }
        }
        if !places.away.isEmpty, let name = await magicDNSName() { places.away.insert(name, at: 0) }
        return places
    }

    /// 100.64.0.0/10, which Tailscale hands its addresses out of.
    private static func isTailscale(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        return parts.count == 4 && parts[0] == 100 && (64..<128).contains(parts[1])
    }

    private static func ownAddresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found: [String] = []
        for interface in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = interface?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let string = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            // Self-assigned addresses mean there is no network behind that port.
            if !string.hasPrefix("169.254."), !found.contains(string) { found.append(string) }
        }
        return found
    }

    /// Asks the `tailscale` command, if there is one, about this Mac only.
    private static func magicDNSName() async -> String? {
        struct Status: Decodable {
            struct Node: Decodable { var DNSName: String? }
            var `Self`: Node?
        }
        guard let output = try? await Shell.run("tailscale", ["status", "--json", "--peers=false"], timeout: .seconds(5)), output.succeeded,
              let name = (try? JSONDecoder().decode(Status.self, from: output.stdout))?.Self?.DNSName else { return nil }
        return MacAddress(name)?.host
    }
    #endif
}

/// One client for each device, however often it connects: what it was shown before the connection broke is
/// still what its owner looked at when they press Push.
private final class DeviceClients: Sendable {
    private struct Key: Hashable { var id: UUID, name: String }
    private let make: @Sendable (String?) -> any HostClient
    private let known = Mutex<[Key: any HostClient]>([:])

    init(make: @escaping @Sendable (String?) -> any HostClient) { self.make = make }

    subscript(device: TrustStore.Device) -> any HostClient {
        known.withLock { known in
            let key = Key(id: device.id, name: device.name), client = known[key] ?? make(device.name)
            known[key] = client
            return client
        }
    }
}
