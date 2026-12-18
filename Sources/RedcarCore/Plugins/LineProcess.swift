import Foundation

/// Runs a child process and hands back its stdout and stderr one line at a time.
/// All callbacks arrive on `queue`, in order.
public final class LineProcess: @unchecked Sendable {
    public let process = Process()
    private let queue: DispatchQueue
    private var outBuffer = Data()
    private var errBuffer = Data()
    private let group = DispatchGroup()
    private let input: Pipe?

    public var onStdoutLine: ((String) -> Void)?
    public var onStderrLine: ((String) -> Void)?
    /// Called after both pipes are drained. Argument is the exit status.
    public var onExit: ((Int32) -> Void)?

    /// - Parameter keepsInputOpen: Give the child a stdin pipe for `send(_:)` instead of /dev/null.
    public init(executable: URL, arguments: [String], directory: URL?, environment: [String: String], queue: DispatchQueue,
                keepsInputOpen: Bool = false) {
        self.queue = queue
        input = keepsInputOpen ? Pipe() : nil
        // Writing to a child that just exited raises SIGPIPE, which would kill the app.
        // Ignoring it turns that into an error that `send` drops.
        if keepsInputOpen { signal(SIGPIPE, SIG_IGN) }
        process.executableURL = executable
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        process.environment = environment
        process.standardInput = input ?? FileHandle.nullDevice
    }

    /// Writes one line to the child's stdin. Needs `keepsInputOpen`.
    public func send(_ line: String) {
        guard let input, process.isRunning else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    public func closeInput() {
        try? input?.fileHandleForWriting.close()
    }

    public func run() throws {
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        attach(out.fileHandleForReading, isStdout: true)
        attach(err.fileHandleForReading, isStdout: false)
        group.enter()
        process.terminationHandler = { [weak self] _ in self?.group.leave() }
        try process.run()
        group.notify(queue: queue) { [weak self] in
            guard let self else { return }
            self.flush(isStdout: true)
            self.flush(isStdout: false)
            self.onExit?(self.process.terminationStatus)
        }
    }

    public var isRunning: Bool { process.isRunning }
    public var pid: Int32 { process.processIdentifier }

    /// SIGINT first (lets `claude -p` finish its turn cleanly), then SIGTERM after `grace`.
    public func stop(grace: TimeInterval = 5) {
        guard process.isRunning else { return }
        process.interrupt()
        // Hold the Process, not self: the owner may drop us right after calling stop().
        queue.asyncAfter(deadline: .now() + grace) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    public func kill() {
        if process.isRunning { process.terminate() }
    }

    private func attach(_ handle: FileHandle, isStdout: Bool) {
        group.enter()
        handle.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard let self else { return }
            if chunk.isEmpty {
                h.readabilityHandler = nil
                self.queue.async { self.group.leave() }
                return
            }
            self.queue.async { self.consume(chunk, isStdout: isStdout) }
        }
    }

    private func consume(_ chunk: Data, isStdout: Bool) {
        if isStdout { outBuffer.append(chunk) } else { errBuffer.append(chunk) }
        while let nl = (isStdout ? outBuffer : errBuffer).firstIndex(of: 0x0A) {
            let buffer = isStdout ? outBuffer : errBuffer
            let lineData = buffer[buffer.startIndex..<nl]
            let rest = Data(buffer[buffer.index(after: nl)...])
            if isStdout { outBuffer = rest } else { errBuffer = rest }
            emit(String(decoding: lineData, as: UTF8.self), isStdout: isStdout)
        }
    }

    private func flush(isStdout: Bool) {
        let buffer = isStdout ? outBuffer : errBuffer
        guard !buffer.isEmpty else { return }
        if isStdout { outBuffer = Data() } else { errBuffer = Data() }
        emit(String(decoding: buffer, as: UTF8.self), isStdout: isStdout)
    }

    private func emit(_ line: String, isStdout: Bool) {
        let clean = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if isStdout { onStdoutLine?(clean) } else { onStderrLine?(clean) }
    }
}
