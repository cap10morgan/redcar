#if os(macOS)
import Foundation
import Synchronization

/// How to find and start Claude Code. Tests swap in their own.
public struct ClaudeLauncher: Sendable {
    /// Given the path from Settings (empty means "find it"), returns the executable, or nil.
    public var locate: @Sendable (_ configuredPath: String) async -> String?
    public var environment: @Sendable () async -> [String: String]
    /// Added after Redcar's own arguments.
    public var extraArguments: [String]

    public init(
        locate: @escaping @Sendable (_ configuredPath: String) async -> String?,
        environment: @escaping @Sendable () async -> [String: String],
        extraArguments: [String] = []
    ) {
        self.locate = locate
        self.environment = environment
        self.extraArguments = extraArguments
    }

    public static let standard = ClaudeLauncher(
        locate: { path in
            let environment = await UserEnvironment.shared.values
            return UserEnvironment.find(path.isEmpty ? "claude" : path, in: environment)
        },
        environment: { await UserEnvironment.shared.values }
    )
}

/// One `claude -p` process with its stdin held open: it serves many turns.
///
/// `events` gives every message in the order it was printed and then exactly one `.exited`.
/// Closing Redcar, however it happens, closes stdin, and Claude Code then ends by itself, but not before its turn
/// is over. `KnownProcess.end` is for one that is still at it when Redcar opens again.
final class ClaudeProcess: Sendable {
    enum Event: Sendable {
        case message(ClaudeMessage)
        case exited(Exit)
    }

    struct Exit: Hashable, Sendable {
        var status: Int32
        /// The end of what it printed to stderr.
        var errorText: String
    }

    struct Launch: Sendable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var folder: String
    }

    let events: AsyncStream<Event>
    let processID: pid_t

    private let continuation: AsyncStream<Event>.Continuation
    private let process: Mutex<Process>
    private let input: Input
    private let family: ProcessFamily

    init(_ launch: Launch) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: launch.folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw LaunchFailure(message: "The folder \(launch.folder) isn’t there any more.")
        }
        let process = Process()
        process.executableURL = URL(filePath: launch.executable)
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = URL(filePath: launch.folder, directoryHint: .isDirectory)
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        self.events = events
        self.continuation = continuation
        input = Input(stdin.fileHandleForWriting)

        let lines = Mutex(LineBuffer())
        let errorTail = Mutex(Data())
        let output = PipeReader(stdout.fileHandleForReading) { chunk in
            for line in lines.withLock({ $0.append(chunk) }) {
                if let message = ClaudeMessage(line: line) { continuation.yield(.message(message)) }
            }
        }
        let errors = PipeReader(stderr.fileHandleForReading) { chunk in
            errorTail.withLock { $0 = ($0 + chunk).suffix(8_000) }
        }
        let input = input
        let family = ProcessFamily()
        self.family = family
        process.terminationHandler = { process in
            // Before anyone hears of the exit: Redcar may be waiting for it to quit itself.
            family.killSurvivors()
            let status = process.terminationStatus
            // Something Claude started may still hold the pipes open, so don't wait for the end of
            // file: everything Claude itself wrote is already in them.
            errors.finish {
                output.finish {
                    if let rest = lines.withLock({ $0.takeRest() }), let message = ClaudeMessage(line: rest) {
                        continuation.yield(.message(message))
                    }
                    let text = errorTail.withLock { String(decoding: $0, as: UTF8.self) }
                    continuation.yield(.exited(Exit(status: status, errorText: text.trimmingCharacters(in: .whitespacesAndNewlines))))
                    continuation.finish()
                    input.close()
                }
            }
        }
        output.start()
        errors.start()
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            output.finish {}
            errors.finish {}
            input.close()
            throw LaunchFailure(message: "Claude Code couldn’t start: \(error.localizedDescription)")
        }
        processID = process.processIdentifier
        self.process = Mutex(process)
    }

    struct LaunchFailure: Error { var message: String }

    deinit { terminate() }

    /// Lines are written in the order of the calls. Writing to a process that has gone does nothing:
    /// `.exited` tells the story.
    func send(_ message: JSONValue) {
        input.write(message.data() + Data("\n".utf8))
    }

    /// Lets Claude Code finish what it is writing and end by itself.
    func closeInput() { input.close() }

    /// Asks it to end, then insists. Also ends anything it started that outlives it.
    func terminate(insistAfter grace: Duration = .seconds(4)) {
        process.withLock { process in
            guard process.isRunning else { return }
            family.remember(descendantsOf: processID)
            process.terminate()
        }
        let grace = Double(grace.components.seconds) + Double(grace.components.attoseconds) / 1e18
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grace) { [family] in family.killRoot() }
    }
}

/// A process told apart from a later one that got the same number.
struct KnownProcess: Codable, Hashable, Sendable {
    var pid: pid_t
    var started: UInt64

    /// Nil if there is none.
    init?(_ pid: pid_t) {
        guard let info = Self.info(pid) else { return nil }
        self.pid = pid
        started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    var isRunning: Bool { KnownProcess(pid) == self }
    /// Whether what started it is gone, and launchd has taken it over.
    var isOrphan: Bool { isRunning && Self.info(pid)?.pbi_ppid == 1 }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    func kill(_ signal: Int32 = SIGKILL) {
        if isRunning { _ = Darwin.kill(pid, signal) }
    }

    /// Asks it to end, then insists, and returns when it and everything it started are gone.
    func end(insistAfter grace: Duration = .seconds(4)) async {
        guard isRunning else { return }
        let family = ProcessFamily()
        family.remember(descendantsOf: pid)
        kill(SIGTERM)
        let end = ContinuousClock.now + grace
        while isRunning, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        family.killRoot()
        family.killSurvivors()
    }
}

/// A process that was told to end, and its descendants at that moment. Tools Claude runs are put in
/// groups of their own, so killing Claude alone, or its group, would leave them behind.
private final class ProcessFamily: Sendable {
    private let members = Mutex<(root: KnownProcess?, others: [KnownProcess])>((nil, []))

    func remember(descendantsOf root: pid_t) {
        var pending = [root]
        var seen: Set<pid_t> = [root]
        var found: [KnownProcess] = []
        while let parent = pending.popLast() {
            for child in Self.children(of: parent) where seen.insert(child).inserted {
                pending.append(child)
                if let child = KnownProcess(child) { found.append(child) }
            }
        }
        members.withLock { members in
            members.root = KnownProcess(root)
            members.others += found
        }
    }

    func killRoot() { members.withLock(\.root)?.kill() }
    func killSurvivors() { members.withLock(\.others).forEach { $0.kill() } }

    private static func children(of pid: pid_t) -> [pid_t] {
        var capacity = 64
        while true {
            var pids = [pid_t](repeating: 0, count: capacity)
            let count = Int(proc_listchildpids(pid, &pids, Int32(capacity * MemoryLayout<pid_t>.size)))
            guard count > 0 else { return [] }
            if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
            capacity *= 4
        }
    }
}

/// Splits output into lines without rescanning what it has already seen, so a line of many
/// megabytes (an image, a large file) costs no more than its length.
struct LineBuffer: Sendable {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [Data] {
        guard let firstBreak = chunk.firstIndex(of: UInt8(ascii: "\n")) else {
            pending.append(chunk)
            return []
        }
        var lines: [Data] = []
        pending.append(chunk[chunk.startIndex..<firstBreak])
        if !pending.isEmpty { lines.append(pending) }
        var rest = chunk[chunk.index(after: firstBreak)...]
        while let next = rest.firstIndex(of: UInt8(ascii: "\n")) {
            if next > rest.startIndex { lines.append(Data(rest[rest.startIndex..<next])) }
            rest = rest[rest.index(after: next)...]
        }
        pending = Data(rest)
        return lines
    }

    mutating func takeRest() -> Data? {
        defer { pending = Data() }
        return pending.isEmpty ? nil : pending
    }
}

/// Writes in order on its own queue, so a child that isn't reading can't block anyone else.
private final class Input: Sendable {
    private let queue = DispatchQueue(label: "Redcar.claude.stdin")
    private let handle: Mutex<FileHandle?>

    init(_ handle: FileHandle) {
        // Writing to a process that has gone must fail, not kill Redcar.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.handle = Mutex(handle)
    }

    func write(_ data: Data) {
        queue.async { [self] in
            guard let handle = handle.withLock({ $0 }) else { return }
            try? handle.write(contentsOf: data)
        }
    }

    func close() {
        queue.async { [self] in
            handle.withLock { handle in
                try? handle?.close()
                handle = nil
            }
        }
    }
}

/// Reads a pipe as data arrives, on one queue, so chunks are handled in order.
private final class PipeReader: Sendable {
    private let queue = DispatchQueue(label: "Redcar.claude.output", qos: .userInitiated)
    private let handle: FileHandle
    private let source: any DispatchSourceRead
    private let onData: @Sendable (Data) -> Void
    private let isDone = Mutex(false)

    init(_ handle: FileHandle, onData: @escaping @Sendable (Data) -> Void) {
        self.handle = handle
        self.onData = onData
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setCancelHandler { try? handle.close() }
    }

    func start() {
        source.setEventHandler { [weak self] in self?.drain(limit: 1 << 20) }
        source.activate()
    }

    /// Takes whatever is left and closes the pipe.
    func finish(then: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            drain(limit: 64 << 20)
            end()
            then()
        }
    }

    private func end() {
        guard isDone.withLock({ done in defer { done = true }; return !done }) else { return }
        source.cancel()
    }

    private func drain(limit: Int) {
        guard !isDone.withLock({ $0 }) else { return }
        var taken = 0
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while taken < limit {
            let count = read(handle.fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                onData(Data(buffer[0..<count]))
                taken += count
            } else if count < 0, errno == EINTR {
                continue
            } else {
                // Nothing for now, or the end of the file.
                if count == 0 { end() }
                return
            }
        }
    }
}
#endif
