#if os(macOS)
import Foundation
import RedcarModel

/// Asks Claude one question and gets one structured answer: writing a trigger, judging a
/// standing answer, writing the morning summary. Never used for agents.
public protocol ClaudeAnswering: Sendable {
    /// `schema` is JSON Schema text for `T`. The call has no tools and leaves no session behind.
    func answer<T: Decodable & Sendable>(_ type: T.Type, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T
}

public enum ClaudeQuality: Sendable {
    /// Small yes/no style judgements.
    case quick
    /// Writing something a person will read or turn on.
    case careful
}
#endif
