#if os(macOS)
import Foundation
import RedcarModel

/// Asks Claude one question and gets one structured answer: writing a trigger, judging a
/// standing answer, writing the morning summary. Never used for agents.
public protocol ClaudeAnswering: Sendable {
    /// `schema` is JSON Schema text for `T`. The call has no tools and leaves no session behind.
    func answer<T: Decodable & Sendable>(_ type: T.Type, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T

    /// Keeps `instructions` apart from the material in `prompt`, which may come from strangers.
    func answer<T: Decodable & Sendable>(_ type: T.Type, instructions: String, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T
}

extension ClaudeAnswering {
    public func answer<T: Decodable & Sendable>(_ type: T.Type, instructions: String, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T {
        try await answer(type, prompt: instructions + "\n\n" + prompt, schema: schema, quality: quality)
    }
}

public enum ClaudeQuality: Sendable {
    /// Small yes/no style judgements.
    case quick
    /// Writing something a person will read or turn on.
    case careful

    var model: String {
        switch self {
        case .quick: "haiku"
        case .careful: "sonnet"
        }
    }

    var budgetUSD: String {
        switch self {
        case .quick: "0.05"
        case .careful: "0.30"
        }
    }

    var timeout: Duration {
        switch self {
        case .quick: .seconds(45)
        case .careful: .seconds(120)
        }
    }
}

/// Runs `claude -p` with no tools, settings, MCP servers or saved session: text in, JSON out.
public struct ClaudeOneShot: ClaudeAnswering {
    typealias Runner = @Sendable (_ command: String, _ arguments: [String], _ input: Data, _ timeout: Duration) async throws -> Shell.Output

    private let claudePath: @Sendable () async -> String
    private let run: Runner

    /// `claudePath` is read before every call. Empty means find `claude` on the PATH.
    public init(claudePath: @escaping @Sendable () async -> String = { "" }) {
        self.init(claudePath: claudePath) { command, arguments, input, timeout in
            let environment = await UserEnvironment.shared.values
            guard UserEnvironment.find(command, in: environment) != nil else {
                throw HostError("Couldn’t find Claude Code on this Mac. Install it, or set where it is in Settings.")
            }
            return try await Shell.run(command, arguments, in: NSTemporaryDirectory(), input: input, timeout: timeout)
        }
    }

    init(claudePath: @escaping @Sendable () async -> String, run: @escaping Runner) {
        self.claudePath = claudePath
        self.run = run
    }

    public func answer<T: Decodable & Sendable>(_ type: T.Type, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T {
        try await answer(type, instructions: "Follow the instructions in the message. Reply only through the structured output.", prompt: prompt, schema: schema, quality: quality)
    }

    public func answer<T: Decodable & Sendable>(_ type: T.Type, instructions: String, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T {
        let path = await claudePath()
        let output = try await run(path.isEmpty ? "claude" : path, [
            "-p", "--model", quality.model, "--output-format", "json", "--json-schema", schema,
            "--system-prompt", instructions, "--tools", "", "--safe-mode", "--strict-mcp-config",
            "--no-session-persistence", "--max-budget-usd", quality.budgetUSD,
        ], Data(prompt.utf8), quality.timeout)
        return try Self.read(type, from: output)
    }

    static func read<T: Decodable>(_ type: T.Type, from output: Shell.Output) throws -> T {
        guard let result = envelope(in: output.stdout) else {
            if output.errorText.contains("unknown option") {
                throw HostError("This needs a newer Claude Code. Run “claude update” in Terminal.")
            }
            let reason = output.errorText.split(whereSeparator: \.isNewline).last.map { ": \($0.prefix(200))" } ?? "."
            throw HostError("Claude Code stopped without answering\(reason)")
        }
        if result["is_error"] as? Bool == true { throw failure(result) }
        guard let answer = result["structured_output"], !(answer is NSNull),
              let data = try? JSONSerialization.data(withJSONObject: answer, options: .fragmentsAllowed),
              let value = try? JSONDecoder().decode(type, from: data) else {
            throw HostError("Claude’s answer couldn’t be read. Try again.")
        }
        return value
    }

    /// The result object, even if something else was printed before it.
    private static func envelope(in stdout: Data) -> [String: Any]? {
        let candidates = [stdout] + stdout.split(separator: UInt8(ascii: "\n")).reversed().map { Data($0) }
        return candidates.lazy
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .first { $0["type"] as? String == "result" }
    }

    private static func failure(_ result: [String: Any]) -> HostError {
        let text = (result["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let status = result["api_error_status"] as? Int
        if result["api_error"] as? String == "no_credential" || status == 401 || text.hasPrefix("Not logged in") {
            return HostError("Claude Code isn’t signed in. Run “claude” in Terminal and sign in.")
        }
        if status == 429 || text.localizedCaseInsensitiveContains("usage limit") || text.localizedCaseInsensitiveContains("hit your limit") {
            return HostError(text.isEmpty ? "Claude’s usage limit is reached. Try again later." : "Claude’s usage limit is reached: \(text.prefix(200))")
        }
        if result["subtype"] as? String == "error_max_budget_usd" {
            return HostError("That was too long for Claude to answer in one go. Try something shorter.")
        }
        return HostError(text.isEmpty ? "Claude couldn’t answer. Try again." : "Claude couldn’t answer: \(text.prefix(300))")
    }
}
#endif
