import Foundation
#if canImport(Security)
import Security
#endif

/// Stores secret config values (API tokens). The Keychain on macOS.
public protocol SecretStore: Sendable {
    func secret(plugin: String, key: String) -> String?
    func setSecret(_ value: String?, plugin: String, key: String) throws
}

/// In-memory secrets, for tests and non-Apple platforms.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func secret(plugin: String, key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values["\(plugin).\(key)"]
    }
    public func setSecret(_ value: String?, plugin: String, key: String) throws {
        lock.lock(); defer { lock.unlock() }
        values["\(plugin).\(key)"] = value
    }
}

#if canImport(Security)
/// Generic-password Keychain items, service "Redcar", account "<plugin>.<key>".
public struct KeychainSecretStore: SecretStore {
    public var service: String
    public init(service: String = "Redcar") { self.service = service }

    public func secret(plugin: String, key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(plugin).\(key)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, plugin: String, key: String) throws {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(plugin).\(key)",
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
#endif

/// Reads and writes config: plain values in `config/<owner>.json`, secrets in the
/// `SecretStore`. The owner is the plugin id, or `category.<Name>` for shared fields.
public struct ConfigStore: Sendable {
    public var paths: RedcarPaths
    public var secrets: SecretStore

    public init(paths: RedcarPaths, secrets: SecretStore) {
        self.paths = paths
        self.secrets = secrets
    }

    public static func platformDefault(paths: RedcarPaths) -> ConfigStore {
        #if canImport(Security)
        return ConfigStore(paths: paths, secrets: KeychainSecretStore())
        #else
        return ConfigStore(paths: paths, secrets: MemorySecretStore())
        #endif
    }

    /// Whose value a field is: the plugin's own, or its category's when `shared`.
    /// Also the Keychain account prefix and the config file name.
    public static func owner(of field: PluginManifest.ConfigField, in manifest: PluginManifest) -> String {
        field.shared ? categoryOwner(manifest.categoryName) : manifest.id
    }

    public static func categoryOwner(_ category: String) -> String {
        "category." + String(category.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Stored non-secret values, without defaults applied.
    public func storedValues(owner: String) -> [String: String] {
        guard let data = try? Data(contentsOf: paths.configFile(for: owner)),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    /// All values, defaults applied, secrets included. For building the trigger's environment.
    public func resolvedValues(for manifest: PluginManifest) -> [String: String] {
        var stored: [String: [String: String]] = [:]
        var out: [String: String] = [:]
        for field in manifest.config {
            let owner = Self.owner(of: field, in: manifest)
            let value: String?
            if field.type == .secret {
                value = secrets.secret(plugin: owner, key: field.key)
            } else {
                if stored[owner] == nil { stored[owner] = storedValues(owner: owner) }
                value = stored[owner]?[field.key] ?? field.defaultValue
            }
            if let value, !value.isEmpty { out[field.key] = field.type == .path ? value.expandingTilde : value }
        }
        return out
    }

    /// Required fields that have no value yet.
    public func missingRequired(for manifest: PluginManifest) -> [PluginManifest.ConfigField] {
        let values = resolvedValues(for: manifest)
        return manifest.config.filter { $0.required && values[$0.key] == nil }
    }

    /// Saves the plugin's own (not shared) fields.
    public func save(_ values: [String: String], for manifest: PluginManifest) throws {
        try write(values, fields: manifest.config.filter { !$0.shared }, owner: manifest.id)
    }

    /// Saves a category's shared fields.
    public func saveShared(_ values: [String: String], fields: [PluginManifest.ConfigField], category: String) throws {
        try write(values, fields: fields.filter(\.shared), owner: Self.categoryOwner(category))
    }

    private func write(_ values: [String: String], fields: [PluginManifest.ConfigField], owner: String) throws {
        var plain = storedValues(owner: owner)
        for field in fields {
            guard let v = values[field.key] else { continue }
            if field.type == .secret {
                try secrets.setSecret(v, plugin: owner, key: field.key)
            } else {
                plain[field.key] = v
            }
        }
        try FileManager.default.createDirectory(at: paths.config, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(plain).write(to: paths.configFile(for: owner), options: .atomic)
    }
}
