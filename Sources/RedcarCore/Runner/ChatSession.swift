import Foundation
import Observation

/// A back-and-forth conversation with Claude Code, shown as a native chat.
///
/// Runs `claude -p` with stream-json on both stdin and stdout, so one process serves
/// many turns. Tool permission prompts come back over stdout as control requests
/// (`--permission-prompt-tool stdio`, the same protocol the Agent SDK uses) and are
/// answered on stdin. If the process exits, the next message starts a new one with
/// `--resume`, so the conversation carries on.
@MainActor
@Observable
public final class ChatSession: Identifiable {
    public let id = UUID()
    public let title: String
    public let workingDirectory: URL

    public private(set) var entries: [RunEntry] = []
    /// Oldest first; the view answers the first.
    public private(set) var pendingPermissions: [PermissionRequest] = []
    /// Claude is working on a turn.
    public private(set) var isWorking = false
    public private(set) var sessionID: String?

    @ObservationIgnored private let claude: URL
    @ObservationIgnored private let extraArguments: [String]
    @ObservationIgnored private var process: LineProcess?
    @ObservationIgnored private var requestCounter = 0

    /// - Parameter extraArguments: More `claude` flags, such as `--model`.
    public init(title: String, workingDirectory: URL, claude: URL, extraArguments: [String] = [], resuming sessionID: String? = nil) {
        self.title = title
        self.workingDirectory = workingDirectory
        self.claude = claude
        self.extraArguments = extraArguments
        self.sessionID = sessionID
    }

    public func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        entries.append(RunEntry(.user, text))
        if process == nil { start() }
        isWorking = true
        process?.send(Self.userMessageLine(text))
    }

    public func answer(_ request: PermissionRequest, allow: Bool) {
        pendingPermissions.removeAll { $0.id == request.id }
        entries.append(RunEntry(.note, "\(allow ? "Allowed" : "Denied") \(request.toolName)"))
        process?.send(Self.permissionResponseLine(request, allow: allow))
    }

    /// Stops the current turn but keeps the conversation.
    public func interrupt() {
        requestCounter += 1
        process?.send(Self.controlRequestLine(id: "redcar-\(requestCounter)", subtype: "interrupt"))
    }

    /// Ends the process. A later `send` resumes the conversation in a new one.
    public func close() {
        process?.closeInput()
        process?.stop()
    }

    // MARK: - Wire format

    /// The argv passed to `claude`, minus the executable.
    nonisolated public static func arguments(resuming sessionID: String?, extra: [String] = []) -> [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--permission-prompt-tool", "stdio",
                    // It asks through a tool UI the chat doesn't draw; plain questions work fine.
                    "--disallowedTools", "AskUserQuestion"]
        if let sessionID { args += ["--resume", sessionID] }
        return args + extra
    }

    nonisolated static func userMessageLine(_ text: String) -> String {
        json(["type": "user", "message": ["role": "user", "content": text], "parent_tool_use_id": NSNull()])
    }

    nonisolated static func permissionResponseLine(_ request: PermissionRequest, allow: Bool) -> String {
        let decision: [String: Any] = allow
            ? ["behavior": "allow", "updatedInput": (try? JSONSerialization.jsonObject(with: request.input)) ?? [:]]
            : ["behavior": "deny", "message": "The user denied this in Redcar."]
        return json(["type": "control_response",
                     "response": ["subtype": "success", "request_id": request.id, "response": decision]])
    }

    nonisolated static func controlRequestLine(id: String, subtype: String) -> String {
        json(["type": "control_request", "request_id": id, "request": ["subtype": subtype]])
    }

    nonisolated private static func json(_ obj: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Process

    private func start() {
        let proc = LineProcess(
            executable: claude,
            arguments: Self.arguments(resuming: sessionID, extra: extraArguments),
            directory: workingDirectory,
            environment: ShellEnvironment.base(),
            queue: .main,
            keepsInputOpen: true
        )
        proc.onStdoutLine = { [weak self] line in
            MainActor.assumeIsolated { self?.apply(ClaudeStreamParser.parse(line: line)) }
        }
        proc.onStderrLine = { [weak self] line in
            guard !line.isEmpty else { return }
            MainActor.assumeIsolated { self?.entries.append(RunEntry(.note, line)) }
        }
        proc.onExit = { [weak self, weak proc] code in
            MainActor.assumeIsolated {
                guard let self, self.process === proc else { return }
                self.process = nil
                self.isWorking = false
                self.pendingPermissions = []
                if code != 0 { self.entries.append(RunEntry(.error, "Claude Code exited with status \(code)")) }
            }
        }
        do {
            try proc.run()
            process = proc
        } catch {
            entries.append(RunEntry(.error, "Could not start claude: \(error.localizedDescription)"))
        }
    }

    func apply(_ out: ClaudeStreamParser.Output) {
        // The final answer already streamed in as an assistant message; don't show it twice.
        entries += out.entries.filter { if case .result(false) = $0.kind { return false } else { return true } }
        if let s = out.sessionID { sessionID = s }
        pendingPermissions += out.permissionRequests
        pendingPermissions.removeAll { out.cancelledRequestIDs.contains($0.id) }
        if out.finalResult != nil {
            isWorking = false
            pendingPermissions = []
        }
    }
}
