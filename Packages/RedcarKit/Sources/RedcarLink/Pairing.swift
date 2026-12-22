import CryptoKit
import Foundation

/// Pairing by numeric comparison, as in Bluetooth Secure Simple Pairing.
///
/// Both ends connect with TLS 1.3 accepting any key, then work out a six-digit code from the two
/// keys TLS proved, a nonce from each end and both names. The host commits to its nonce before it
/// sees the device's. Someone in the middle has to show each end a different key, and so gets one
/// blind guess in a million at making the codes match. The outcome is just two public keys to
/// pin; no secret is ever sent or shared.
///
///     device -> hello(name)
///     host   -> offer(name, commitment)
///     device -> nonce
///     host   -> nonce                  both show the code
///     each   -> answer(yes or no)      as soon as its person has decided
///     host   -> done                   after it saved the device's key
enum Pairing {
    static let version = 1
    static let maxFrame = 4096
    static let nonceSize = 32

    struct Timing: Sendable {
        /// For everything before the code is on screen. No person is involved, so it can be short.
        var greeting = Duration.seconds(10)
        /// For two people to compare the numbers.
        var comparing = Duration.seconds(120)
    }

    enum Refusal: String, Codable, Sendable { case busy, deviceOutdated, hostOutdated, sameDevice }

    enum Message: Codable, Sendable {
        case hello(version: Int, name: String)
        case offer(name: String, commitment: Data)
        case nonce(Data)
        case answer(Bool)
        case done(appVersion: String, port: UInt16, addresses: [String])
        case refused(Refusal)
    }

    static func newNonce() -> Data { SymmetricKey(size: .init(bitCount: nonceSize * 8)).withUnsafeBytes { Data($0) } }

    /// Every field is length-prefixed so that no two different sets of fields hash the same.
    private static func hash(_ label: String, _ parts: [Data]) -> Data {
        var hasher = SHA256()
        for part in [Data(label.utf8)] + parts {
            hasher.update(data: withUnsafeBytes(of: UInt32(part.count).bigEndian) { Data($0) })
            hasher.update(data: part)
        }
        return Data(hasher.finalize())
    }

    static func commitment(host: Fingerprint, device: Fingerprint, hostNonce: Data) -> Data {
        hash("redcar pairing commitment v1", [host.bytes, device.bytes, hostNonce])
    }

    /// Names go in exactly as they were sent, so that both ends hash the same bytes.
    static func code(host: Fingerprint, device: Fingerprint, hostNonce: Data, deviceNonce: Data, hostName: String, deviceName: String) -> String {
        let digest = hash("redcar pairing code v1", [host.bytes, device.bytes, hostNonce, deviceNonce, Data(hostName.utf8), Data(deviceName.utf8)])
        let number = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(number)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// Names come from strangers and are shown to a person who is about to decide something, so
    /// nothing in them may hide or rearrange text.
    static func displayName(_ name: String) -> String {
        let clean = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) && !$0.properties.isDefaultIgnorableCodePoint }
        let short = String(String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespaces).prefix(40))
        return short.isEmpty ? "Unnamed device" : short
    }
}

/// Shows the code to the person at this end and returns whether they said that it matches. BOTH
/// ends must ask: if only the host did, an impostor could tell the device that pairing worked.
/// Must return soon after its task is cancelled; that is how it learns that the other side gave up.
public typealias ConfirmCode = @Sendable (_ code: String, _ otherName: String) async -> Bool

extension LinkChannel {
    func send(_ message: Pairing.Message) async throws { try await send(Wire.encode(message)) }

    func receivePairing() async throws -> Pairing.Message {
        let message = try Wire.decode(Pairing.Message.self, from: await receive())
        if case .refused(let refusal) = message {
            switch refusal {
            case .busy: throw LinkError.busy
            case .deviceOutdated: throw LinkError.outdated(.thisDevice)
            case .hostOutdated: throw LinkError.outdated(.thatMac)
            case .sameDevice: throw LinkError.thisIsMe
            }
        }
        return message
    }
}
