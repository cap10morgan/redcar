import CryptoKit
import Foundation
import Security

/// SHA-256 of a device's P-256 public key. This, not a name or an address, is who a device is.
public struct Fingerprint: Hashable, Sendable {
    let bytes: Data

    init(publicKey: Data) { bytes = Data(SHA256.hash(data: publicKey)) }

    /// A stable id made from the key, so nobody can claim another device's id.
    public var id: UUID {
        let b = [UInt8](bytes.prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

extension Fingerprint: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let data = try container.decode(Data.self)
        guard data.count == SHA256.byteCount else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a key fingerprint")
        }
        bytes = data
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bytes)
    }
}

/// The long-lived key pair of one device. The private key never leaves the device, not even
/// while pairing.
public struct DeviceIdentity: Sendable {
    private let key: P256.Signing.PrivateKey

    /// A new key. Use an `IdentityStore` to get this device's own.
    public init() { key = P256.Signing.PrivateKey() }
    init(rawKey: Data) throws { key = try P256.Signing.PrivateKey(rawRepresentation: rawKey) }

    var rawKey: Data { key.rawRepresentation }
    public var fingerprint: Fingerprint { Fingerprint(publicKey: key.publicKey.x963Representation) }

    /// The key wrapped in a throwaway self-signed certificate, because TLS wants one. Peers pin
    /// the key and ignore everything else in it, so it can be made afresh every time.
    func tlsIdentity() throws -> sec_identity_t {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        guard
            let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil),
            let certificate = SecCertificateCreateWithData(nil, try certificateDER() as CFData),
            let identity = SecIdentityCreate(nil, certificate, secKey),
            let tlsIdentity = sec_identity_create(identity)
        else { throw LinkError.identity("Redcar couldn’t use this device’s key.") }
        return tlsIdentity
    }

    /// The smallest X.509 certificate that carries the key (RFC 5280, no extensions).
    func certificateDER() throws -> Data {
        let ecdsaWithSHA256 = der(0x30, der(0x06, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])))
        let commonName = der(0x30, der(0x06, Data([0x55, 0x04, 0x03])) + der(0x0C, Data("Redcar".utf8)))
        let name = der(0x30, der(0x31, commonName))
        // 99991231235959Z is RFC 5280's "no expiry"; trust ends by removing the device instead.
        let validity = der(0x30, der(0x17, Data("200101000000Z".utf8)) + der(0x18, Data("99991231235959Z".utf8)))
        let toBeSigned = der(0x30,
            der(0xA0, der(0x02, Data([2]))) + der(0x02, Data([1])) + ecdsaWithSHA256
                + name + validity + name + key.publicKey.derRepresentation)
        let signature = try key.signature(for: toBeSigned).derRepresentation
        return der(0x30, toBeSigned + ecdsaWithSHA256 + der(0x03, Data([0]) + signature))
    }
}

/// One DER element. Lengths up to 65535 are plenty here.
private func der(_ tag: UInt8, _ body: Data) -> Data {
    let n = body.count
    let length: [UInt8] = n < 0x80 ? [UInt8(n)]
        : n < 0x100 ? [0x81, UInt8(n)]
        : [0x82, UInt8(n >> 8), UInt8(n & 0xFF)]
    return Data([tag] + length) + body
}
