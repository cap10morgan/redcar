import Foundation
import Security
import Synchronization

/// Where a device keeps its own key.
public protocol IdentityStore: Sendable {
    /// This device's identity, made on first use.
    func identity() throws -> DeviceIdentity
}

/// For tests and previews.
public final class MemoryIdentityStore: IdentityStore {
    private let kept = DeviceIdentity()
    public init() {}
    public func identity() -> DeviceIdentity { kept }
}

/// Keeps the key in a file only the user can read. For trying Redcar out in a folder of its own,
/// where it must neither use nor disturb this device's real key.
public struct FileIdentityStore: IdentityStore {
    private let file: URL
    public init(file: URL) { self.file = file }

    public func identity() throws -> DeviceIdentity {
        if FileManager.default.fileExists(atPath: file.path) { return try DeviceIdentity(rawKey: Data(contentsOf: file)) }
        let new = DeviceIdentity()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: file.path, contents: new.rawKey, attributes: [.posixPermissions: 0o600]) else {
            throw LinkError.identity("Redcar couldn’t write this device’s key to \(file.path).")
        }
        return new
    }
}

/// Keeps the key in the Keychain: only on this device, never in iCloud or in a backup that is
/// restored elsewhere, and readable once the device was unlocked after starting up.
public struct KeychainIdentityStore: IdentityStore {
    private let service: String
    private static let account = "device-key"

    public init(service: String = "io.github.cap10morgan.Redcar.link") { self.service = service }

    /// A new key makes every paired device a stranger, so one is made only if the Keychain is
    /// sure there is none. Any other trouble is reported, never papered over.
    public func identity() throws -> DeviceIdentity {
        if let key = try load() { return try Self.identity(from: key) }
        let new = DeviceIdentity()
        do {
            try add(new.rawKey)
            return new
        } catch KeychainError.status(errSecDuplicateItem) {
            // Another copy of Redcar was faster.
            guard let key = try load() else { throw Self.problem(errSecDuplicateItem) }
            return try Self.identity(from: key)
        } catch KeychainError.status(let status) {
            throw Self.problem(status)
        }
    }

    private enum KeychainError: Error { case status(OSStatus) }

    private static func identity(from key: Data) throws -> DeviceIdentity {
        do { return try DeviceIdentity(rawKey: key) } catch {
            throw LinkError.identity("This device’s Redcar key is damaged. Delete “Redcar device key” from the Keychain, then pair your devices again.")
        }
    }

    private static func problem(_ status: OSStatus) -> LinkError {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return .identity("Redcar couldn’t get this device’s key from the Keychain: \(reason)")
    }

    private func query(dataProtection: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: Self.account,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain] = true
            query[kSecAttrSynchronizable] = false
        }
        return query
    }

    /// The modern Keychain needs an app signed by a team. A Mac build from source is usually
    /// signed "to run locally", and then only the login keychain is open to it.
    private static let keychains: [Bool] = {
        #if os(macOS)
        [true, false]
        #else
        [true]
        #endif
    }()

    private func load() throws -> Data? {
        for dataProtection in Self.keychains {
            var query = query(dataProtection: dataProtection)
            query[kSecReturnData] = true
            query[kSecMatchLimit] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            switch status {
            case errSecSuccess:
                guard let data = item as? Data else { throw Self.problem(errSecDecode) }
                return data
            case errSecItemNotFound: continue
            case errSecMissingEntitlement where dataProtection && Self.keychains.count > 1: continue
            default: throw Self.problem(status)
            }
        }
        return nil
    }

    private func add(_ key: Data) throws {
        var last = errSecMissingEntitlement
        for dataProtection in Self.keychains {
            var item = query(dataProtection: dataProtection)
            item[kSecValueData] = key
            item[kSecAttrLabel] = "Redcar device key"
            if dataProtection { item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
            last = SecItemAdd(item as CFDictionary, nil)
            if last == errSecSuccess { return }
            if last != errSecMissingEntitlement { break }
        }
        throw KeychainError.status(last)
    }

    /// For tests, which must not leave keys behind.
    func delete() {
        for dataProtection in Self.keychains { SecItemDelete(query(dataProtection: dataProtection) as CFDictionary) }
    }
}
