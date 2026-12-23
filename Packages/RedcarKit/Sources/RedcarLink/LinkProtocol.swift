import Foundation
import RedcarModel

/// What the two ends say to each other once both keys are proven.
///
///     host   -> Welcome          the device was let in
///     device -> Begin            it understands this version and wants updates
///     host   -> HostMessage...   updates and answers
///     device -> DeviceMessage... commands
enum LinkProtocol {
    /// Raise it with every change to these messages or to anything in RedcarModel they carry:
    /// the values are encoded as they are, so an older Redcar can't read a newer one's.
    static let version = 3
    /// The oldest version this Redcar can still talk to.
    static let oldest = 3

    /// Nil if both can talk.
    static func outdated(theirs: Version, ours: Version) -> LinkError.Outdated? {
        if theirs.version < ours.oldest { return .thatMac }
        if ours.version < theirs.oldest { return .thisDevice }
        return nil
    }
}

/// The part of `Welcome` and `Begin` that must never change shape.
struct Version: Codable, Equatable, Sendable {
    var version = LinkProtocol.version
    var oldest = LinkProtocol.oldest
}

struct Welcome: Codable, Sendable {
    var version: Int
    var oldest: Int
    /// Different every time the host's server is made. It remembers which commands it carried
    /// out only for as long as that lasts.
    var run: UUID
    var name: String
    var appVersion: String
    /// Where this Mac can be reached from other networks, so that a device paired at home still
    /// finds it from elsewhere.
    var addresses: [String]
    var port: UInt16
}

enum DeviceMessage: Codable, Sendable {
    /// The id stays the same when a command is sent again after a lost connection.
    case command(UUID, HostCommand)
    /// Whoever asked is no longer waiting.
    case cancel(UUID)
    case ping
}

enum HostMessage: Codable, Sendable {
    case update(HostUpdate)
    case result(UUID, HostResult)
    case failure(UUID, String)
    case pong
}

enum Wire {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        // A stray NaN in a cost must not take the connection down.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        do { return try decoder.decode(type, from: data) } catch { throw LinkError.badMessage }
    }
}

extension HostCommand {
    /// Whether doing it twice is the same as doing it once. Everything else is carried out once
    /// even if it arrives again. Loading a transcript has to run again after a reconnect, because
    /// it is what makes the host send that transcript's updates to this connection.
    var isRepeatable: Bool {
        switch self {
        case .openTranscript, .loadTranscriptPart, .closeTranscript, .loadChanges, .loadShipPlan, .searchFiles, .listSlashCommands, .previewTrigger: true
        default: false
        }
    }
}
