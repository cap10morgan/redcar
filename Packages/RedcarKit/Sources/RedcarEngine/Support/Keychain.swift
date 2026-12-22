#if os(macOS)
import Foundation
import RedcarModel
import Security

/// Where a secret is kept. Tests keep it in memory.
protocol SecretStoring: Sendable {
    /// Nil if nothing is saved.
    func read() throws -> Data?
    func save(_ secret: Data) throws
    func delete() throws
}

/// A file only the user can read. For trying Redcar out in a folder of its own, where it must neither use
/// nor disturb the real sign-in.
struct SecretFile: SecretStoring {
    var url: URL

    func read() throws -> Data? { FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil }

    func save(_ secret: Data) throws {
        try delete()
        guard FileManager.default.createFile(atPath: url.path, contents: secret, attributes: [.posixPermissions: 0o600]) else {
            throw HostError("Redcar couldn’t write to \(url.path).")
        }
    }

    func delete() throws { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } }
}

/// One item in the user's login keychain.
struct KeychainItem: SecretStoring {
    var service: String
    var account: String

    static let jira = KeychainItem(service: "io.github.cap10morgan.Redcar.jira", account: "jira")

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    func read() throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.error(status) }
        return result as? Data
    }

    func save(_ secret: Data) throws {
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: secret] as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging([kSecValueData: secret, kSecAttrLabel: "Redcar: Jira API token"]) { $1 }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> HostError {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return HostError("The Keychain didn’t allow that: \(reason)")
    }
}
#endif
