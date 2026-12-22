#if os(macOS)
import Foundation
import RedcarModel
import Synchronization

/// Runs a command and collects what it prints. For short jobs; agents use `ClaudeProcess`.
public enum Shell {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: Data
        public var stderr: Data
        public var text: String { String(decoding: stdout, as: UTF8.self) }
        public var errorText: String { String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        public var succeeded: Bool { status == 0 }
    }

    /// `command` is a full path or a name to find on the user's PATH.
    /// Throws if it can't start, runs past `timeout`, or the task is cancelled. A non-zero
    /// exit is not an error here: callers decide what it means.
    /// What it leaves running in the background goes on, unless it is stopped or `endsLeftovers` is set.
    public static func run(
        _ command: String,
        _ arguments: [String] = [],
        in folder: String? = nil,
        environment extra: [String: String] = [:],
        input: Data? = nil,
        timeout: Duration = .seconds(60),
        endsLeftovers: Bool = false
    ) async throws -> Output {
        let environment = await UserEnvironment.shared.values.merging(extra) { _, new in new }
        guard let executable = UserEnvironment.find(command, in: environment) else {
            throw HostError("Couldn't find “\(command)” on this Mac.")
        }
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = environment
        if let folder { process.currentDirectoryURL = URL(filePath: folder, directoryHint: .isDirectory) }
        guard let output = try await RunningProcess(process, endsLeftovers: endsLeftovers).run(input: input, timeout: timeout) else {
            throw HostError("“\((command as NSString).lastPathComponent)” took too long and was stopped.")
        }
        return output
    }
}

/// Owns one `Process` so that starting, finishing and killing can happen on different threads.
private final class RunningProcess: Sendable {
    private struct State {
        var process: Process
        var killed = false
    }

    private let state: Mutex<State>
    private let endsLeftovers: Bool
    private let ended = Atomic(false)

    init(_ process: sending Process, endsLeftovers: Bool = false) {
        state = Mutex(State(process: process))
        self.endsLeftovers = endsLeftovers
    }

    /// Nil if it took longer than `timeout` and was stopped.
    func run(input: Data?, timeout: Duration) async throws -> Shell.Output? {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Shell.Output?.self) { group in
                group.addTask { try await self.run(input: input) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    return nil
                }
                defer { group.cancelAll() }
                let output = try await group.next() ?? nil
                if output == nil { kill() }
                try Task.checkCancellation()
                return output
            }
        } onCancel: {
            kill()
        }
    }

    private func kill() {
        state.withLock { state in
            state.killed = true
            Self.end(groupOf: state.process)
        }
    }

    /// Foundation gives every child a process group of its own, so this reaches what it started too,
    /// also when the child itself has gone.
    private static func end(groupOf process: Process) {
        let pid = process.processIdentifier
        guard pid > 0, Darwin.kill(-pid, SIGTERM) == 0 else { return }
        // Some tools ignore SIGTERM; don't leave them behind.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { Darwin.kill(-pid, SIGKILL) }
    }

    private func run(input: Data?) async throws -> Shell.Output {
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        let exit = AsyncStream<Int32>.makeStream()
        try state.withLock { state in
            guard !state.killed else { throw CancellationError() }
            state.process.standardOutput = out
            state.process.standardError = err
            state.process.standardInput = input == nil ? FileHandle.nullDevice : stdin
            state.process.terminationHandler = { [self] process in
                if endsLeftovers { Self.end(groupOf: process) }
                ended.store(true, ordering: .releasing)
                exit.continuation.yield(process.terminationStatus)
                exit.continuation.finish()
            }
            try state.process.run()
        }
        async let stdout = drain(out.fileHandleForReading)
        async let stderr = drain(err.fileHandleForReading)
        if let input {
            // The child may exit without reading everything; that must not kill us.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let handle = stdin.fileHandleForWriting
            Thread.detachNewThread {
                try? handle.write(contentsOf: input)
                try? handle.close()
            }
        }
        var status: Int32 = -1
        for await code in exit.stream { status = code }
        let output = await Shell.Output(status: status, stdout: stdout, stderr: stderr)
        await waitUntilStopped()
        return output
    }

    /// Whoever stopped it may be about to delete the folder it worked in.
    private func waitUntilStopped() async {
        guard let pid = state.withLock({ $0.killed ? $0.process.processIdentifier : nil }) else { return }
        // Detached, because the task this runs in has usually been cancelled.
        await Task.detached {
            let end = ContinuousClock.now + .seconds(3)
            while Darwin.kill(-pid, 0) == 0, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        }.value
    }

    /// Reads until the command closes its output. Something it left running in the background may
    /// never do that, or go on printing for ever, so reading ends a second after the command does.
    /// Blocking reads belong on their own thread, not in the shared pool.
    private func drain(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { [self] in
                var data = Data()
                var end: ContinuousClock.Instant?
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let descriptor = handle.fileDescriptor
                while end.map({ ContinuousClock.now < $0 }) ?? true {
                    if end == nil, ended.load(ordering: .acquiring) { end = .now + .seconds(1) }
                    var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&waiting, 1, 100)
                    if ready == 0 || ready < 0 && errno == EINTR { continue }
                    let count = read(descriptor, &buffer, buffer.count)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer[..<count])
                }
                try? handle.close()
                continuation.resume(returning: data)
            }
        }
    }
}

/// The environment the user's terminal has. Apps opened from Finder get a bare one,
/// without Homebrew or `~/.local/bin` on PATH.
public actor UserEnvironment {
    public static let shared = UserEnvironment()

    private let shell: String?
    private let patience: Duration
    private let limit: Duration
    private let pause: Duration

    private var found: [String: String]?
    /// Over when the shell has answered, or when it has had long enough for now.
    private var waiting: Task<Void, Never>?
    private var isAsking = false
    private var nextTry = ContinuousClock.now
    private var report: (@Sendable (String) -> Void)?

    /// - Parameters:
    ///   - patience: How long the first to ask waits. After that the bare environment has to do.
    ///   - limit: How long the shell may take in all. If it answers late, that still counts from then on.
    ///   - pause: How long to leave a shell alone that didn't answer.
    init(shell: String? = nil, patience: Duration = .seconds(8), limit: Duration = .seconds(60), pause: Duration = .seconds(60)) {
        self.shell = shell
        self.patience = patience
        self.limit = limit
        self.pause = pause
    }

    public var values: [String: String] {
        get async {
            if let found { return found }
            if !isAsking, ContinuousClock.now >= nextTry { ask() }
            await waiting?.value
            return found ?? Self.complete([:])
        }
    }

    /// Called once, with words for a person, if the user's shell doesn't answer.
    func onProblem(_ report: @escaping @Sendable (String) -> Void) { self.report = report }

    private func ask() {
        isAsking = true
        let (answered, answer) = AsyncStream.makeStream(of: Never.self)
        waiting = Task { for await _ in answered {} }
        Task {
            found = await Self.load(shell, limit: limit).map(Self.complete)
            isAsking = false
            nextTry = .now + pause
            answer.finish()
            guard found == nil else { return }
            report?("Your shell didn’t answer, so agents and triggers run without the settings from its startup files. Redcar keeps trying.")
            report = nil
        }
        Task { [patience] in
            try? await Task.sleep(for: patience)
            answer.finish()
        }
    }

    private static func load(_ shell: String?, limit: Duration) async -> [String: String]? {
        let own = ProcessInfo.processInfo.environment
        let shell = (shell ?? own["SHELL"]).flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let marker = "__REDCAR_ENV__"
        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = ["-l", "-i", "-c", "printf \(marker); /usr/bin/env -0"]
        process.environment = own
        guard let output = try? await RunningProcess(process).run(input: nil, timeout: limit),
              let start = output.stdout.range(of: Data(marker.utf8))?.upperBound else { return nil }
        return output.stdout[start...].split(separator: 0).reduce(into: [:]) { result, pair in
            guard let equals = pair.firstIndex(of: UInt8(ascii: "=")) else { return }
            result[String(decoding: pair[..<equals], as: UTF8.self)] = String(decoding: pair[pair.index(after: equals)...], as: UTF8.self)
        }
    }

    private static func complete(_ found: [String: String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.merging(found) { _, new in new }
        // A Redcar started from inside a Claude Code session must not look like part of it.
        for key in environment.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") || key == "PWD" || key == "OLDPWD" || key == "SHLVL" {
            if key == "CLAUDE_CODE_USE_BEDROCK" || key == "CLAUDE_CODE_USE_VERTEX" { continue }
            environment[key] = nil
        }
        let home = NSHomeDirectory()
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        path += extra.filter { !path.contains($0) }
        environment["PATH"] = path.joined(separator: ":")
        return environment
    }

    public static func find(_ command: String, in environment: [String: String]) -> String? {
        let command = (command as NSString).expandingTildeInPath
        if command.contains("/") { return FileManager.default.isExecutableFile(atPath: command) ? command : nil }
        return (environment["PATH"] ?? "").split(separator: ":").lazy.map { "\($0)/\(command)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
#endif
