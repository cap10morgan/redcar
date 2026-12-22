#if os(macOS)
import Foundation
import RedcarModel

/// Git in one folder. It never prompts, pages or opens an editor, and its output doesn't depend on
/// the user's settings or language.
struct Git: Sendable {
    var folder: String
    /// Added to the user's environment. Tests use it to swap the git configuration.
    var environment: [String: String] = [:]

    func at(_ folder: String) -> Git { Git(folder: folder, environment: environment) }

    /// Runs a command that only reads. The caller decides what a non-zero exit means.
    func run(_ arguments: [String], input: Data? = nil, extra: [String: String] = [:]) async throws -> Shell.Output {
        try checkFolder()
        var environment = await Self.environment(adding: self.environment.merging(extra) { _, new in new })
        // Reading must not take the index lock while an agent is using it.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        let options = ["--no-pager", "-c", "core.quotePath=false", "-c", "color.ui=false", "-c", "diff.suppressBlankEmpty=false"]
        let command = await Self.command(environment) + options + arguments
        return try await Shell.run(command[0], Array(command.dropFirst()), in: folder, environment: environment, input: input, timeout: .seconds(120))
    }

    /// What a reading command printed. Throws git's own words if it fails.
    func data(_ arguments: [String], input: Data? = nil) async throws -> Data {
        let output = try await run(arguments, input: input)
        guard output.succeeded else { throw HostError(output.errorText.tidiedOutput) }
        return output.stdout
    }

    /// As `data`, without the newline git adds at the end.
    func text(_ arguments: [String]) async throws -> String {
        let text = String(decoding: try await data(arguments), as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    /// NUL-separated output.
    func list(_ arguments: [String], input: Data? = nil) async throws -> [String] {
        try await data(arguments, input: input).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    func succeeds(_ arguments: [String]) async -> Bool {
        (try? await run(arguments))?.succeeded ?? false
    }

    /// Runs a command that changes something, reaches the network or starts the user's hooks.
    func change(_ arguments: [String], input: Data? = nil, timeout: Duration) async throws -> CommandGroup.Result {
        try checkFolder()
        let environment = await Self.environment(adding: environment)
        return try await CommandGroup.run(await Self.command(environment) + arguments, in: folder, environment: environment, input: input, timeout: timeout, name: "“git \(arguments.first ?? "")”")
    }

    private func checkFolder() throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw HostError("The folder “\(folder)” no longer exists.")
        }
    }

    static func environment(adding extra: [String: String]) async -> [String: String] {
        [
            // One language, still UTF-8 so that hooks handle file names properly.
            "LC_ALL": "en_US.UTF-8", "LANGUAGE": "en",
            "GIT_PAGER": "cat", "GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true",
            "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/false",
            // ssh would otherwise ask on the terminal Redcar was started from, where nobody is looking.
            "SSH_ASKPASS": "/usr/bin/false", "SSH_ASKPASS_REQUIRE": "force",
        ].merging(extra) { _, new in new }
    }

    /// `git`, without inherited variables that would point it at another repository.
    private static func command(_ extra: [String: String]) async -> [String] {
        let inherited = await UserEnvironment.shared.values
        let misleading = ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_NAMESPACE", "GIT_PREFIX", "GIT_EXTERNAL_DIFF", "GIT_DIFF_OPTS"]
            .filter { inherited[$0] != nil || extra[$0] != nil }
        return misleading.isEmpty ? ["git"] : ["/usr/bin/env"] + misleading.flatMap { ["-u", $0] } + ["git"]
    }
}

/// Runs a command that may start others, such as hooks, `ssh` or a setup script. Its output goes to a
/// file, not a pipe, so something it leaves in the background can't hold us up, and stopping it also
/// stops everything it started.
enum CommandGroup {
    struct Result: Sendable {
        var status: Int32
        /// Standard output and errors, in the order they were printed.
        var output: String
        var succeeded: Bool { status == 0 }
    }

    private static let script = """
        set -m
        out=$1; shift
        "$@" >"$out" 2>&1 <&0 &
        job=$!
        trap 'kill -TERM -$job; sleep 1; kill -KILL -$job' TERM
        wait $job
        """

    static func run(_ command: [String], in folder: String, environment: [String: String] = [:], input: Data? = nil, timeout: Duration, name: String) async throws -> Result {
        let log = FileManager.default.temporaryDirectory.appending(path: "redcar-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        do {
            let output = try await Shell.run("/bin/bash", ["-c", script, "redcar", log.path] + command, in: folder, environment: environment, input: input, timeout: timeout)
            return Result(status: output.status, output: read(log))
        } catch is HostError {
            throw HostError("\(name) took too long and was stopped.\(read(log).asDetail)")
        }
    }

    /// The end of the log, which is where failures explain themselves.
    private static func read(_ log: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > 65_536 ? end - 65_536 : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self).tidiedOutput
    }
}

extension String {
    /// Command output fit to show a person: no colour codes, progress bars or passwords in addresses,
    /// and only the end if it is long.
    var tidiedOutput: String {
        let plain = replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").withoutCredentials
        let lines = plain.replacing("\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(separator: "\r").last ?? "" }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 3_000 ? "…" + text.suffix(3_000) : text
    }

    /// Hides the user name and password or token some remotes carry.
    var withoutCredentials: String {
        replacing(/(https?:\/\/)[^\/@\s]+@/) { $0.output.1 }
    }

    /// Set under a sentence, or nothing if there is nothing to add.
    var asDetail: String { isEmpty ? "" : "\n\n\(self)" }

    /// The first line, shortened to fit where one line is expected.
    func firstLine(limit: Int) -> String {
        let line = split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.count > limit ? line.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}
#endif
