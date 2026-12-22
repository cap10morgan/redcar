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
