import Foundation
import Synchronization

/// Which devices may control this Mac, and which Macs this device may control.
///
/// None of it is secret (public key hashes, names, addresses), so it is a plain file. Changing it
/// does grant access, but whoever can write here can already run anything as this user.
public final class TrustStore: Sendable {
    /// A device this Mac lets in.
    public struct Device: Codable, Hashable, Sendable, Identifiable {
        public var key: Fingerprint
        public var name: String
        public var lastSeen: Date?
        public var id: UUID { key.id }

        public init(key: Fingerprint, name: String, lastSeen: Date? = nil) {
            self.key = key
            self.name = name
            self.lastSeen = lastSeen
        }
    }

    /// A Mac this device paired with.
    public struct Mac: Codable, Hashable, Sendable, Identifiable {
        public var key: Fingerprint
        public var name: String
        /// What the person typed, if they didn't pick the Mac from the list.
        public var address: String?
        /// Where the Mac last said it can be reached from outside its own network.
        public var knownAddresses: [String]
        public var port: UInt16
        public var lastSeen: Date?
        public var id: UUID { key.id }

        public init(key: Fingerprint, name: String, address: String? = nil, knownAddresses: [String] = [], port: UInt16 = LinkPort.link, lastSeen: Date? = nil) {
            self.key = key
            self.name = name
            self.address = address
            self.knownAddresses = knownAddresses
            self.port = port
            self.lastSeen = lastSeen
        }

        /// Whether it is known under this name or address.
        public func isAt(_ host: String) -> Bool {
            places.contains { $0.host.caseInsensitiveCompare(host) == .orderedSame }
        }

        /// Where to try, best first. Without the ones that make no sense, whoever they came from.
        var places: [MacAddress] {
            var seen = Set<MacAddress>()
            return ((address.map { [$0] } ?? []) + knownAddresses.prefix(4))
                .compactMap { MacAddress($0) }
                .map { MacAddress(host: $0.host, port: port) }
                .filter { seen.insert($0).inserted }
        }
    }

    private struct Contents: Codable {
        var devices: [Device] = []
        var macs: [Mac] = []
        /// The port in use when the usual one was taken, to get the same one next time.
        var fallbackPort: UInt16?
    }

    private let file: URL?
    private let contents: Mutex<Contents>
    private let trouble: Mutex<String?>

    /// Set when the file couldn't be read, in which case nobody is trusted, or when the last
    /// change couldn't be saved. Changes count from the moment they are made either way.
    public var problem: String? { trouble.withLock { $0 } }

    /// `file` nil keeps everything in memory.
    public init(file: URL?) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else {
            contents = Mutex(Contents())
            let isUnreadable = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            trouble = Mutex(isUnreadable ? "Redcar couldn’t read its list of paired devices." : nil)
            return
        }
        if let saved = try? JSONDecoder().decode(Contents.self, from: data) {
            contents = Mutex(saved)
            trouble = Mutex(nil)
        } else {
            // Kept for whoever wants to look into it, but never used and never overwritten.
            let aside = file.appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: file, to: aside)
            contents = Mutex(Contents())
            trouble = Mutex("Redcar’s list of paired devices was damaged, so it started a new one. Pair your devices again.")
        }
    }

    public var devices: [Device] { contents.withLock(\.devices) }
    public var macs: [Mac] { contents.withLock(\.macs) }
    var fallbackPort: UInt16? { contents.withLock(\.fallbackPort) }

    func device(_ key: Fingerprint) -> Device? { contents.withLock { $0.devices.first { $0.key == key } } }
    public func mac(_ id: UUID) -> Mac? { contents.withLock { $0.macs.first { $0.id == id } } }

    func allow(_ device: Device) {
        change { contents in
            contents.devices.removeAll { $0.key == device.key }
            contents.devices.append(device)
        }
    }

    func disallow(_ key: Fingerprint) { change { $0.devices.removeAll { $0.key == key } } }

    func saw(_ key: Fingerprint, at date: Date = .now) {
        change { contents in
            if let i = contents.devices.firstIndex(where: { $0.key == key }) { contents.devices[i].lastSeen = date }
        }
    }

    func setFallbackPort(_ port: UInt16) { change { $0.fallbackPort = port } }

    /// Adds a Mac, or replaces what was known about it.
    public func save(_ mac: Mac) {
        change { contents in
            if let i = contents.macs.firstIndex(where: { $0.key == mac.key }) { contents.macs[i] = mac } else { contents.macs.append(mac) }
        }
    }

    /// Changes a Mac if it is still paired, so a late update can't bring back a forgotten one.
    public func updateMac(_ id: UUID, _ body: (inout Mac) -> Void) {
        change { contents in
            if let i = contents.macs.firstIndex(where: { $0.id == id }) { body(&contents.macs[i]) }
        }
    }

    public func forgetMac(_ id: UUID) { change { $0.macs.removeAll { $0.id == id } } }

    private func change(_ body: (inout Contents) -> Void) {
        // Writing inside the lock keeps an older version from landing on top of a newer one.
        contents.withLock { contents in
            body(&contents)
            guard let file else { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try encoder.encode(contents).write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                trouble.withLock { $0 = nil }
            } catch {
                trouble.withLock { $0 = "Redcar couldn’t save its list of paired devices, so this change will be gone after a restart: \(error.localizedDescription)" }
            }
        }
    }
}
