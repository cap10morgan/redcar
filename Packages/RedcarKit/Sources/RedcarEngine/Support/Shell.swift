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
    public static func run(
        _ command: String,
        _ arguments: [String] = [],
        in folder: String? = nil,
        environment extra: [String: String] = [:],
        input: Data? = nil,
        timeout: Duration = .seconds(60)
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
        let running = RunningProcess(process)
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Output?.self) { group in
                group.addTask { try await running.run(input: input) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    return nil
                }
                defer { group.cancelAll(); running.kill() }
                guard let first = try await group.next(), let output = first else {
                    throw HostError("“\((command as NSString).lastPathComponent)” took too long and was stopped.")
                }
                try Task.checkCancellation()
                return output
            }
        } onCancel: {
            running.kill()
        }
    }
}

/// Owns one `Process` so that starting, finishing and killing can happen on different threads.
private final class RunningProcess: Sendable {
    private struct State {
        var process: Process
        var killed = false
    }

    private let state: Mutex<State>
    private let ended = Atomic(false)

    init(_ process: sending Process) { state = Mutex(State(process: process)) }

    func kill() {
        state.withLock { state in
            state.killed = true
            guard state.process.isRunning else { return }
            // Foundation gives every child a process group of its own, so this reaches what it started too.
            let pid = state.process.processIdentifier
            Darwin.kill(-pid, SIGTERM)
            // Some tools ignore SIGTERM; don't leave them behind.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                self.state.withLock { if $0.process.isRunning { Darwin.kill(-pid, SIGKILL) } }
            }
        }
    }

    func run(input: Data?) async throws -> Shell.Output {
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        let exit = AsyncStream<Int32>.makeStream()
        try state.withLock { state in
            guard !state.killed else { throw CancellationError() }
            state.process.standardOutput = out
            state.process.standardError = err
            state.process.standardInput = input == nil ? FileHandle.nullDevice : stdin
            state.process.terminationHandler = { [self] process in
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
        return Shell.Output(status: status, stdout: await stdout, stderr: await stderr)
    }

    /// Reads until the command closes its output. Something it left running in the background may
    /// never do that, so once the command itself has ended, a quiet second is taken for the end.
    /// Blocking reads belong on their own thread, not in the shared pool.
    private func drain(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { [self] in
                var data = Data(), quiet = 0
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let descriptor = handle.fileDescriptor
                while quiet < 10 {
                    var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&waiting, 1, 100)
                    if ready < 0, errno == EINTR { continue }
                    if ready == 0 {
                        quiet = ended.load(ordering: .acquiring) ? quiet + 1 : 0
                        continue
                    }
                    let count = read(descriptor, &buffer, buffer.count)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer[..<count])
                    quiet = 0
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

    private var loading: Task<[String: String], Never>?

    public var values: [String: String] {
        get async {
            if let loading { return await loading.value }
            let task = Task { await Self.load() }
            loading = task
            return await task.value
        }
    }

    private static func load() async -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        let shell = own["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let marker = "__REDCAR_ENV__"
        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = ["-l", "-i", "-c", "printf \(marker); /usr/bin/env -0"]
        process.environment = own
        let running = RunningProcess(process)
        let found = await withTaskGroup(of: [String: String]?.self) { group in
            group.addTask {
                guard let output = try? await running.run(input: nil),
                      let start = output.stdout.range(of: Data(marker.utf8))?.upperBound else { return nil }
                return output.stdout[start...].split(separator: 0).reduce(into: [:]) { result, pair in
                    guard let equals = pair.firstIndex(of: UInt8(ascii: "=")) else { return }
                    result[String(decoding: pair[..<equals], as: UTF8.self)] = String(decoding: pair[pair.index(after: equals)...], as: UTF8.self)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            let first = await group.next() ?? nil
            running.kill()
            group.cancelAll()
            return first
        }
        var environment = own.merging(found ?? [:]) { _, new in new }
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
