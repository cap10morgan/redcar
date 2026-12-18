import Foundation

/// Runs a category's `login` and `check` commands for the one-button sign-in.
public enum ServiceLogin {
    public enum Status: Equatable, Sendable {
        case signedIn(String)
        case signedOut(String)
        /// The plugin declares no check command.
        case unknown
    }

    public struct Context: Sendable {
        public var login: PluginManifest.Login
        public var pluginDirectory: URL
        public var environment: [String: String]
    }

    /// Runs `check`, giving up after 15 seconds.
    public static func check(_ ctx: Context) async -> Status {
        guard let check = ctx.login.check else { return .unknown }
        let (code, out, err) = await run(check, ctx, timeout: 15, onLine: nil)
        let first = (out.first ?? err.first ?? "").trimmingCharacters(in: .whitespaces)
        return code == 0 ? .signedIn(first.isEmpty ? "Signed in" : first)
                         : .signedOut(first.isEmpty ? "Not signed in" : first)
    }

    /// Runs `command`, streaming its output (stdout and stderr) to `onLine`. Allows
    /// five minutes to finish signing in in the browser.
    public static func login(_ ctx: Context, onLine: @escaping @Sendable (String) -> Void) async -> Bool {
        let (code, _, _) = await run(ctx.login.command, ctx, timeout: 300, onLine: onLine)
        return code == 0
    }

    static func run(_ command: [String], _ ctx: Context, timeout: TimeInterval,
                    onLine: (@Sendable (String) -> Void)?) async -> (Int32, [String], [String]) {
        guard let resolved = TriggerSupervisor.resolve(command, in: ctx.pluginDirectory) else {
            let why = "Can't find \(command.first ?? "the login command")"
            onLine?(why)
            return (127, [], [why])
        }
        let (exe, args) = resolved
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "redcar.login")
            let proc = LineProcess(executable: exe, arguments: args, directory: ctx.pluginDirectory,
                                   environment: ctx.environment, queue: queue)
            var out: [String] = [], err: [String] = []
            proc.onStdoutLine = { out.append($0); onLine?($0) }
            proc.onStderrLine = { err.append($0); onLine?($0) }
            proc.onExit = { code in continuation.resume(returning: (code, out, err)) }
            do {
                try proc.run()
            } catch {
                continuation.resume(returning: (126, [], [error.localizedDescription]))
                return
            }
            queue.asyncAfter(deadline: .now() + timeout) { [proc] in proc.kill() }
        }
    }
}
