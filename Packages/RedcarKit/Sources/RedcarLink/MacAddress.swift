import Foundation
import Network

/// The ports Redcar listens on. Both are unassigned at IANA and below the range systems hand
/// out by themselves. They are fixed so that typing a name or an address is enough.
public enum LinkPort {
    public static let link: UInt16 = 47470
    public static let pairing: UInt16 = 47471
}

/// What a person types to reach a Mac: `studio`, `studio.example.ts.net:47471`, `100.64.0.1`.
public struct MacAddress: Hashable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: UInt16?

    public init(host: String, port: UInt16? = nil) {
        self.host = host
        self.port = port
    }

    /// Nil if it can't be the name or IPv4 address of a Mac.
    public init?(_ typed: String) {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        while text.hasSuffix("/") { text.removeLast() }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let first = parts.first else { return nil }
        let name = first.hasSuffix(".") ? first.dropLast() : first
        let allowed = name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-._".unicodeScalars.contains($0) }
        guard !name.isEmpty, name.count <= 253, allowed, !name.hasPrefix("."), !name.contains("..") else { return nil }
        // Digits and dots only: it has to be a whole address, or the system would guess the rest.
        if name.allSatisfy({ $0.isNumber || $0 == "." }), IPv4Address(String(name)) == nil || name.split(separator: ".").count != 4 { return nil }
        host = String(name)
        if parts.count == 2 {
            guard let number = UInt16(parts[1]), number > 0 else { return nil }
            port = number
        }
    }

    public var description: String { port.map { "\(host):\($0)" } ?? host }

    func endpoint(defaultPort: UInt16) -> NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port ?? defaultPort) ?? .any)
    }
}
