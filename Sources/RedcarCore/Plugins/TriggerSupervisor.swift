import Foundation

public enum TriggerStatus: Equatable, Sendable {
    case idle
    case running
    /// Poll mode: waiting for the next run.
    case waiting(next: Date)
    /// Stream mode: crashed, restarting after a backoff.
    case restarting(at: Date, exitCode: Int32)
    case failed(String)
    case stopped
}

/// Runs one plugin's trigger command and turns its stdout into new events.
///
/// - poll: run the command every `intervalSeconds`, kill it after `timeoutSeconds`.
/// - stream: keep the command running; restart it with exponential backoff if it exits.
///
/// Each event id fires at most once per plugin (see `SeenEventStore`). On the very
/// first run of a poll trigger, ids are recorded but not fired unless the manifest
/// sets `fireOnFirstRun`.
public final class TriggerSupervisor: @unchecked Sendable {
    public let manifest: PluginManifest
    public let pluginDirectory: URL
    public let stateDirectory: URL
    private let environment: [String: String]
    private let seen: SeenEventStore
    private let queue: DispatchQueue

    public var onEvent: ((PluginEvent) -> Void)?
    public var onLog: ((String) -> Void)?
    public var onStatus: ((TriggerStatus) -> Void)?

    private var current: LineProcess?
    private var timer: DispatchWorkItem?
    private var stopped = true
    private var backoff: TimeInterval = 2
    private var baselineRun = false

    /// - Parameter config: resolved config values, secrets included.
    public init(manifest: PluginManifest, pluginDirectory: URL, stateDirectory: URL, config: [String: String]) {
        self.manifest = manifest
        self.pluginDirectory = pluginDirectory
        self.stateDirectory = stateDirectory
        self.queue = DispatchQueue(label: "redcar.trigger.\(manifest.id)")
        self.seen = SeenEventStore(stateDirectory: stateDirectory)
        var env = Self.environment(manifest: manifest, pluginDirectory: pluginDirectory, stateDirectory: stateDirectory, config: config)
        env["REDCAR_TRIGGER_MODE"] = manifest.trigger.mode.rawValue
        self.environment = env
    }

    public func start() {
        queue.async { [self] in
            guard stopped else { return }
            stopped = false
            try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            launch()
        }
    }

    public func stop() {
        queue.async { [self] in
            stopped = true
            timer?.cancel()
            timer = nil
            current?.stop(grace: 2)
            current = nil
            status(.stopped)
        }
    }

    /// Run a poll trigger now instead of waiting for the timer.
    public func pollNow() {
        queue.async { [self] in
            guard !stopped, manifest.trigger.mode == .poll, current == nil else { return }
            timer?.cancel()
            launch()
        }
    }

    /// Forget every seen event id. The next poll counts as a first run again.
    public func resetSeen() {
        queue.async { [self] in seen.reset() }
    }

    // MARK: - Internals (on `queue`)

    /// What every plugin command (trigger, login, check) runs with.
    static func environment(manifest: PluginManifest, pluginDirectory: URL, stateDirectory: URL, config: [String: String]) -> [String: String] {
        var env = ShellEnvironment.base()
        env["REDCAR_PLUGIN_ID"] = manifest.id
        env["REDCAR_PLUGIN_DIR"] = pluginDirectory.path
        env["REDCAR_STATE_DIR"] = stateDirectory.path
        for (k, v) in config { env["REDCAR_CONFIG_\(k.uppercased())"] = v }
        return env
    }

    func resolveExecutable() -> (URL, [String])? {
        Self.resolve(manifest.trigger.command, in: pluginDirectory)
    }

    static func resolve(_ command: [String], in pluginDirectory: URL) -> (URL, [String])? {
        var argv = command
        guard !argv.isEmpty else { return nil }
        let first = argv.removeFirst()
        if first.hasPrefix("./") || first.hasPrefix("../") {
            let url = pluginDirectory.appendingPathComponent(first).standardizedFileURL
            // Must stay inside the plugin folder.
            guard url.path.hasPrefix(pluginDirectory.standardizedFileURL.path + "/") else { return nil }
            return (url, argv)
        }
        guard let url = ShellEnvironment.which(first) else { return nil }
        return (url, argv)
    }

    private func launch() {
        guard !stopped else { return }
        guard let resolved = resolveExecutable() else {
            status(.failed("Can't find \(manifest.trigger.command.first ?? "")"))
            return
        }
        let (exe, args) = resolved
        if exe.isFileURL, FileManager.default.fileExists(atPath: exe.path),
           !FileManager.default.isExecutableFile(atPath: exe.path) {
            status(.failed("\(exe.lastPathComponent) is not executable (chmod +x it)"))
            return
        }
        baselineRun = manifest.trigger.mode == .poll && !seen.exists && !manifest.trigger.fireOnFirstRun
        let proc = LineProcess(executable: exe, arguments: args, directory: pluginDirectory, environment: environment, queue: queue)
        proc.onStdoutLine = { [weak self] line in self?.handle(line: line) }
        proc.onStderrLine = { [weak self] line in self?.onLog?(line) }
        proc.onExit = { [weak self, weak proc] code in
            guard let self, let proc, self.current === proc else { return }
            self.current = nil
            self.exited(code)
        }
        do {
            try proc.run()
        } catch {
            status(.failed("Could not start trigger: \(error.localizedDescription)"))
            return
        }
        current = proc
        status(.running)
        if manifest.trigger.mode == .poll {
            let timeout = TimeInterval(manifest.trigger.timeoutSeconds)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self, weak proc] in
                guard let self, let proc, self.current === proc, proc.isRunning else { return }
                self.onLog?("Trigger timed out after \(Int(timeout))s; killing it")
                proc.kill()
            }
        }
    }

    private func handle(line: String) {
        do {
            guard let event = try PluginEvent.parse(line: line) else { return }
            let isNew = seen.insert(event.id)
            if manifest.trigger.mode == .stream { seen.save() }
            if isNew && !baselineRun { onEvent?(event) }
        } catch {
            onLog?("Ignored stdout line that isn't an event: \(line.prefix(200))")
        }
    }

    private func exited(_ code: Int32) {
        if code != 0 { onLog?("Trigger exited with status \(code)") }
        guard !stopped else { return }
        switch manifest.trigger.mode {
        case .poll:
            // A failed first run must not count as the baseline.
            if code == 0 || seen.exists { seen.save() }
            if baselineRun && code == 0 {
                onLog?("First run: recorded existing items as seen without firing")
            }
            schedule(after: TimeInterval(manifest.trigger.intervalSeconds))
            if code != 0 { status(.failed("Last run exited with status \(code); retrying on schedule")) }
        case .stream:
            seen.save()
            let delay = backoff
            backoff = min(backoff * 2, 300)
            status(.restarting(at: Date().addingTimeInterval(delay), exitCode: code))
            let work = DispatchWorkItem { [weak self] in self?.launch() }
            timer = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func schedule(after interval: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.launch() }
        timer = work
        status(.waiting(next: Date().addingTimeInterval(interval)))
        queue.asyncAfter(deadline: .now() + interval, execute: work)
    }

    private func status(_ s: TriggerStatus) {
        if case .running = s, manifest.trigger.mode == .stream {
            // Reset backoff once a stream has stayed up for a minute.
            queue.asyncAfter(deadline: .now() + 60) { [weak self] in
                if self?.current != nil { self?.backoff = 2 }
            }
        }
        onStatus?(s)
    }
}
