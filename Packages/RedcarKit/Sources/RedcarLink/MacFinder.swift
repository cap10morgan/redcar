import Foundation
import Network
import Synchronization

/// Looks for Macs running Redcar on the local network.
///
/// Everything found here is a claim that anyone on the network can make. It only decides where to
/// try; keys and, when pairing, two people comparing numbers decide who it is.
public final class MacFinder: Sendable {
    static let linkService = "_redcar._tcp"
    static let pairingService = "_redcar-pair._tcp"
    static let keyHint = "key"
    static func hint(for key: Fingerprint) -> String { key.id.uuidString }

    public struct NearbyMac: Hashable, Sendable, Identifiable {
        public var id: UUID
        public var name: String
        /// Whether it is showing that it takes new devices right now.
        public var acceptsPairing: Bool
    }

    public struct Findings: Equatable, Sendable {
        /// By name.
        public var macs: [NearbyMac] = []
        /// Why looking doesn't work, ready to show.
        public var problem: String?
        public init() {}
    }

    private struct Service {
        var id: UUID
        var name: String
        var endpoint: NWEndpoint
    }

    private struct State {
        var browsers: [String: NWBrowser] = [:]
        var services: [String: [Service]] = [:]
        var problems: [String: String] = [:]
        /// Changes with every start and stop, so that late callbacks can tell.
        var generation = 0
        var last = Findings()
    }

    private let own: UUID?
    private let types: [String]
    private let onChange: @Sendable (Findings) -> Void
    private let queue = DispatchQueue(label: "redcar.link.finder")
    private let state = Mutex(State())

    /// `own` is left out of the findings: a Mac sees itself on the network too.
    public convenience init(own: Fingerprint?, onChange: @escaping @Sendable (Findings) -> Void) {
        self.init(own: own, types: [Self.linkService, Self.pairingService], onChange: onChange)
    }

    init(own: Fingerprint?, types: [String], onChange: @escaping @Sendable (Findings) -> Void) {
        self.own = own?.id
        self.types = types
        self.onChange = onChange
    }

    deinit { for browser in state.withLock({ Array($0.browsers.values) }) { browser.cancel() } }

    /// Starts looking, or starts over: a browser doesn't survive an iPhone going to sleep.
    public func start() {
        stop()
        let generation = state.withLock { $0.generation }
        for type in types { browse(type, generation) }
    }

    public func stop() {
        let browsers = state.withLock { state in
            state.generation += 1
            defer {
                state.browsers = [:]
                state.services = [:]
                state.problems = [:]
            }
            return Array(state.browsers.values)
        }
        for browser in browsers { browser.cancel() }
        tell()
    }

    /// Where the Mac with this id says it takes connections.
    func linkEndpoints(of mac: UUID) -> [NWEndpoint] { endpoints(Self.linkService, mac) }
    func pairingEndpoints(of mac: UUID) -> [NWEndpoint] { endpoints(Self.pairingService, mac) }

    private func endpoints(_ type: String, _ mac: UUID) -> [NWEndpoint] {
        state.withLock { ($0.services[type] ?? []).filter { $0.id == mac }.prefix(3).map(\.endpoint) }
    }

    private func browse(_ type: String, _ generation: Int) {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
        let isCurrent = state.withLock { state in
            guard state.generation == generation else { return false }
            state.browsers[type] = browser
            return true
        }
        guard isCurrent else { return }
        browser.stateUpdateHandler = { [weak self, weak browser] new in
            guard let self, let browser else { return }
            switch new {
            // A browser that isn't allowed to look says so only after it was ready.
            case .ready: queue.asyncAfter(deadline: .now() + 2) { [weak self, weak browser] in
                if let browser { self?.works(browser, type) }
            }
            // It doesn't recover by itself once the person allows it.
            case .waiting(let error), .failed(let error): replace(browser, type, generation, after: LinkError(error))
            default: break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let services = results.prefix(200).compactMap { result -> Service? in
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      let id = record[Self.keyHint].flatMap(UUID.init(uuidString:)) else { return nil }
                return Service(id: id, name: Pairing.displayName(name), endpoint: result.endpoint)
            }
            self?.found(services, type, generation)
        }
        browser.start(queue: queue)
    }

    private func works(_ browser: NWBrowser, _ type: String) {
        state.withLock { if $0.browsers[type] === browser { $0.problems[type] = nil } }
        tell()
    }

    private func replace(_ browser: NWBrowser, _ type: String, _ generation: Int, after error: LinkError) {
        let isCurrent = state.withLock { state in
            guard state.browsers[type] === browser else { return false }
            state.browsers[type] = nil
            state.services[type] = nil
            state.problems[type] = error == .localNetworkDenied ? LinkError.localNetworkWords : "Redcar can’t look for Macs right now. It keeps trying."
            return true
        }
        guard isCurrent else { return }
        browser.cancel()
        tell()
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.browse(type, generation) }
    }

    private func found(_ services: [Service], _ type: String, _ generation: Int) {
        state.withLock { if $0.generation == generation { $0.services[type] = services.sorted { $0.name < $1.name } } }
        tell()
    }

    private func tell() {
        let new: Findings? = state.withLock { state in
            let pairing = state.services[Self.pairingService] ?? []
            var macs: [UUID: NearbyMac] = [:]
            for service in pairing + (state.services[Self.linkService] ?? []) where service.id != own && macs[service.id] == nil {
                macs[service.id] = NearbyMac(id: service.id, name: service.name, acceptsPairing: pairing.contains { $0.id == service.id })
            }
            let sorted = macs.values.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
            var findings = Findings()
            findings.macs = sorted
            findings.problem = state.problems.values.first
            guard findings != state.last else { return nil }
            state.last = findings
            return findings
        }
        if let new { onChange(new) }
    }
}
