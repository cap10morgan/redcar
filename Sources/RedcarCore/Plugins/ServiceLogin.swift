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
        await checkAndDiscover(ctx).status
    }

    /// Runs `check`; like `login`, it may report settings through `$REDCAR_LOGIN_CONFIG`
    /// (only when signed in). Callers fill only empty settings with them, since check runs often.
    public static func checkAndDiscover(_ ctx: Context) async -> (status: Status, discovered: [String: String]) {
        guard let check = ctx.login.check else { return (.unknown, [:]) }
        let ((code, out, err), discovered) = await withConfigFile(ctx) { await run(check, $0, timeout: 15, onLine: nil) }
        let first = (out.first ?? err.first ?? "").trimmingCharacters(in: .whitespaces)
        return code == 0 ? (.signedIn(first.isEmpty ? "Signed in" : first), discovered)
                         : (.signedOut(first.isEmpty ? "Not signed in" : first), [:])
    }

    /// Runs `body` with `REDCAR_LOGIN_CONFIG` pointing at a private temp file, then reads it.
    static func withConfigFile<T>(_ ctx: Context, _ body: (Context) async -> T) async -> (T, [String: String]) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("redcar-login-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        var withFile = ctx
        withFile.environment["REDCAR_LOGIN_CONFIG"] = file.path
        let result = await body(withFile)
        let values = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        return (result, values)
    }

    /// Runs `command`, streaming its output (stdout and stderr) to `onLine`. Allows
    /// five minutes to finish signing in in the browser.
    ///
    /// The command may write a JSON object of string values to `$REDCAR_LOGIN_CONFIG`: settings
    /// it discovered while signing in (a Jira site, an email). They come back in `discovered`;
    /// `PluginRegistry.applyDiscovered` saves the ones the plugins declare.
    public static func login(_ ctx: Context, onLine: @escaping @Sendable (String) -> Void) async -> (ok: Bool, discovered: [String: String]) {
        let ((code, _, _), discovered) = await withConfigFile(ctx) { await run(ctx.login.command, $0, timeout: 300, onLine: onLine) }
        return code == 0 ? (true, discovered) : (false, [:])
    }

    /// Runs `logout`. Exit 0 means the sign-in is gone.
    public static func logout(_ ctx: Context) async -> Bool {
        guard let logout = ctx.login.logout else { return false }
        return await run(logout, ctx, timeout: 30, onLine: nil).0 == 0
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
