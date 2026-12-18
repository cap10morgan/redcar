import Foundation
import Observation

/// One Claude Code run started (or waiting to be started) by a plugin event.
@MainActor
@Observable
public final class ClaudeRun: Identifiable {
    public enum Status: Equatable, Sendable {
        /// Waiting for the user to click Run (the action has `autoRun: false`).
        case awaitingApproval
        /// Approved, waiting for a free slot.
        case queued
        case running
        case succeeded
        case failed(String)
        case cancelled
        case dismissed

        public var isFinished: Bool {
            switch self {
            case .succeeded, .failed, .cancelled, .dismissed: return true
            default: return false
            }
        }
    }

    public let id = UUID()
    public let pluginID: String
    public let pluginName: String
    public let event: PluginEvent
    public let action: PluginManifest.Action
    public let prompt: String
    public let workingDirectory: String
    /// `action.env`, rendered.
    public let environment: [String: String]
    public let createdAt = Date()

    public internal(set) var status: Status
    public internal(set) var entries: [RunEntry] = []
    public internal(set) var startedAt: Date?
    public internal(set) var finishedAt: Date?
    public internal(set) var sessionID: String?
    public internal(set) var costUSD: Double?
    public internal(set) var finalResult: String?

    @ObservationIgnored var process: LineProcess?
    @ObservationIgnored var transcript: FileHandle?

    init(pluginID: String, pluginName: String, event: PluginEvent, action: PluginManifest.Action, prompt: String, workingDirectory: String, environment: [String: String] = [:], status: Status) {
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.event = event
        self.action = action
        self.prompt = prompt
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.status = status
    }

    /// `claude --resume <id>` picks the conversation up in a terminal.
    public var resumeCommand: String? {
        sessionID.map { "cd \(Self.shellQuote(workingDirectory)) && claude --resume \($0)" }
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Builds prompts from plugin events and runs `claude -p` headless, a few at a time.
@MainActor
@Observable
public final class ActionRunner {
    /// Newest first.
    public private(set) var runs: [ClaudeRun] = []
    public var maxConcurrentRuns = 2
    /// Overrides the `claude` lookup (the app's "Claude Code path" setting). Empty = find on PATH.
    public var claudePath: String = ""
    public let paths: RedcarPaths

    public init(paths: RedcarPaths) {
        self.paths = paths
    }

    /// Turns a plugin event into a run. Starts it right away if the action says `autoRun`.
    @discardableResult
    public func handle(event: PluginEvent, from plugin: LoadedPlugin, config: [String: String]) -> ClaudeRun? {
        guard let manifest = plugin.manifest else { return nil }
        let template = PromptTemplate(event: event, config: config, plugin: manifest, pluginDirectory: plugin.directory)
        let run = ClaudeRun(
            pluginID: manifest.id,
            pluginName: manifest.name,
            event: event,
            action: manifest.action,
            prompt: template.render(manifest.action.prompt),
            workingDirectory: template.render(manifest.action.workingDirectory).expandingTilde,
            environment: manifest.action.env.mapValues { template.render($0).expandingTilde },
            status: manifest.action.autoRun ? .queued : .awaitingApproval
        )
        runs.insert(run, at: 0)
        pump()
        return run
    }

    public func approve(_ run: ClaudeRun) {
        guard run.status == .awaitingApproval else { return }
        run.status = .queued
        pump()
    }

    public func dismiss(_ run: ClaudeRun) {
        guard run.status == .awaitingApproval || run.status == .queued else { return }
        run.status = .dismissed
    }

    public func cancel(_ run: ClaudeRun) {
        switch run.status {
        case .running: run.process?.stop()  // status set when it exits
        case .queued, .awaitingApproval: run.status = .cancelled
        default: break
        }
    }

    public func clearFinished() {
        runs.removeAll { $0.status.isFinished }
    }

    /// The argv passed to `claude`, minus the executable.
    nonisolated public static func arguments(prompt: String, action: PluginManifest.Action) -> [String] {
        var args = ["-p", prompt, "--output-format", "stream-json", "--verbose"]
        if !action.allowedTools.isEmpty {
            args += ["--allowedTools", action.allowedTools.joined(separator: ",")]
        }
        if let mode = action.permissionMode, !mode.isEmpty { args += ["--permission-mode", mode] }
        if let model = action.model, !model.isEmpty { args += ["--model", model] }
        if let extra = action.appendSystemPrompt, !extra.isEmpty { args += ["--append-system-prompt", extra] }
        return args
    }

    // MARK: - Internals

    private var runningCount: Int { runs.filter { $0.status == .running }.count }

    private func pump() {
        while runningCount < maxConcurrentRuns,
              let next = runs.last(where: { $0.status == .queued }) {
            start(next)
        }
    }

    private func claudeExecutable() -> URL? {
        let override = claudePath.trimmingCharacters(in: .whitespaces)
        if !override.isEmpty { return ShellEnvironment.which(override.expandingTilde) }
        return ShellEnvironment.which("claude")
    }

    private func start(_ run: ClaudeRun) {
        run.startedAt = Date()
        run.status = .running
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: run.workingDirectory, isDirectory: &isDir), isDir.boolValue else {
            finish(run, .failed("Working folder \(run.workingDirectory) does not exist"))
            return
        }
        guard let claude = claudeExecutable() else {
            finish(run, .failed("Couldn't find the claude command. Install Claude Code or set its path in Settings."))
            return
        }

        try? FileManager.default.createDirectory(at: paths.runs, withIntermediateDirectories: true)
        let transcriptURL = paths.runs.appendingPathComponent("\(run.id.uuidString).jsonl")
        FileManager.default.createFile(atPath: transcriptURL.path, contents: nil)
        run.transcript = try? FileHandle(forWritingTo: transcriptURL)

        var env = ShellEnvironment.base().merging(run.environment) { _, plugin in plugin }
        env["REDCAR_PLUGIN_ID"] = run.pluginID
        env["REDCAR_EVENT_ID"] = run.event.id
        let proc = LineProcess(
            executable: claude,
            arguments: Self.arguments(prompt: run.prompt, action: run.action),
            directory: URL(fileURLWithPath: run.workingDirectory),
            environment: env,
            // Main queue keeps stdout lines and the exit in order, and the UI reads these.
            queue: .main
        )
        proc.onStdoutLine = { [weak self, weak run] line in
            MainActor.assumeIsolated {
                guard let run else { return }
                run.transcript?.write(Data((line + "\n").utf8))
                self?.apply(ClaudeStreamParser.parse(line: line), to: run)
            }
        }
        proc.onStderrLine = { [weak run] line in
            guard !line.isEmpty else { return }
            MainActor.assumeIsolated { run?.entries.append(RunEntry(.note, line)) }
        }
        proc.onExit = { [weak self, weak run] code in
            MainActor.assumeIsolated {
                guard let self, let run else { return }
                if run.status != .running { return }
                if code == 130 || code == 143 {
                    self.finish(run, .cancelled)
                } else if code != 0 || run.finalResult == nil {
                    self.finish(run, .failed("claude exited with status \(code)"))
                } else {
                    self.finish(run, .succeeded)
                }
            }
        }
        run.entries.append(RunEntry(.note, "Running claude in \(run.workingDirectory)"))
        do {
            try proc.run()
            run.process = proc
        } catch {
            finish(run, .failed("Could not start claude: \(error.localizedDescription)"))
        }
    }

    private func apply(_ out: ClaudeStreamParser.Output, to run: ClaudeRun) {
        run.entries += out.entries
        if let s = out.sessionID { run.sessionID = s }
        if let c = out.costUSD { run.costUSD = c }
        if let r = out.finalResult { run.finalResult = r }
        if out.isError == true, run.status == .running {
            // claude may still exit 0 after an API error; keep the reason.
            run.entries.append(RunEntry(.error, "Claude Code reported an error"))
        }
    }

    private func finish(_ run: ClaudeRun, _ status: ClaudeRun.Status) {
        var final = status
        if case .succeeded = status, run.entries.contains(where: { $0.kind == .result(isError: true) }) {
            final = .failed(run.finalResult ?? "Claude Code reported an error")
        }
        if case .failed(let why) = final { run.entries.append(RunEntry(.error, why)) }
        run.status = final
        run.finishedAt = Date()
        run.process = nil
        try? run.transcript?.close()
        run.transcript = nil
        pump()
    }
}
