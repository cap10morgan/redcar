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
        if ctx.login.terminal { return await loginInTerminal(ctx, onLine: onLine) }
        let (code, _, _) = await run(ctx.login.command, ctx, timeout: 300, onLine: onLine)
        return code == 0
    }

    /// Opens the login command in Terminal and waits for `check` to pass.
    static func loginInTerminal(_ ctx: Context, onLine: @escaping @Sendable (String) -> Void,
                                poll: TimeInterval = 2.5, timeout: TimeInterval = 300,
                                open: ([String]) -> Bool = openWithTerminal) async -> Bool {
        let fm = FileManager.default
        // A private folder: the script carries config values, secrets included.
        let dir = fm.temporaryDirectory.appendingPathComponent("redcar-login-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            onLine("Couldn't prepare the login: \(error.localizedDescription)")
            return false
        }
        defer { try? fm.removeItem(at: dir) }
        let script = dir.appendingPathComponent("login.command")
        do {
            try terminalScript(ctx).write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            onLine("Couldn't prepare the login: \(error.localizedDescription)")
            return false
        }
        guard open([script.path]) else {
            onLine("Couldn't open Terminal")
            return false
        }
        onLine("Finish signing in in the Terminal window…")
        guard ctx.login.check != nil else { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
            if case .signedIn = await check(ctx) { return true }
        }
        onLine("Timed out waiting for the Terminal login")
        return false
    }

    /// A `.command` file Terminal runs: the plugin's environment, then the login command.
    static func terminalScript(_ ctx: Context) -> String {
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var lines = ["#!/bin/sh", "cd \(quote(ctx.pluginDirectory.path)) || exit 1"]
        for (k, v) in ctx.environment.sorted(by: { $0.key < $1.key }) where k == "PATH" || k.hasPrefix("REDCAR_") {
            lines.append("export \(k)=\(quote(v))")
        }
        lines.append(ctx.login.command.map(quote).joined(separator: " "))
        lines.append("echo; echo 'You can close this window.'")
        return lines.joined(separator: "\n") + "\n"
    }

    static func openWithTerminal(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", "Terminal"] + args
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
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
