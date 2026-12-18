import XCTest
@testable import RedcarCore

final class TriggerSupervisorTests: XCTestCase {
    /// Writes a plugin whose trigger prints `lines`.
    func makePlugin(script: String, mode: PluginManifest.Trigger.Mode = .poll, fireOnFirstRun: Bool = false) throws -> (PluginManifest, URL, URL) {
        let dir = try tempDir()
        let trigger = dir.appendingPathComponent("trigger.sh")
        try ("#!/bin/sh\n" + script).write(to: trigger, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trigger.path)
        var t = PluginManifest.Trigger(command: ["./trigger.sh"], mode: mode, fireOnFirstRun: fireOnFirstRun)
        t.intervalSeconds = 3600
        let m = PluginManifest(id: "t", name: "T", version: "1", trigger: t, action: .init(prompt: "p", workingDirectory: "/tmp"))
        return (m, dir, try tempDir())
    }

    func collect(_ sup: TriggerSupervisor, count: Int, timeout: TimeInterval = 5) -> [PluginEvent] {
        let lock = NSLock()
        var events: [PluginEvent] = []
        let done = expectation(description: "events")
        done.expectedFulfillmentCount = count
        sup.onEvent = { e in lock.lock(); events.append(e); lock.unlock(); done.fulfill() }
        sup.start()
        wait(for: [done], timeout: timeout)
        sup.stop()
        lock.lock(); defer { lock.unlock() }
        return events
    }

    func testPollPassesConfigAndDedupes() throws {
        let (m, dir, state) = try makePlugin(script: """
        echo '{"id":"a","title":"'"$REDCAR_CONFIG_NAME"'"}'
        echo 'noise'
        echo '{"id":"a","title":"dup"}'
        echo '{"id":"b","title":"'"$(basename "$REDCAR_STATE_DIR")"'"}'
        """, fireOnFirstRun: true)
        let sup = TriggerSupervisor(manifest: m, pluginDirectory: dir, stateDirectory: state, config: ["name": "wes"])
        let events = collect(sup, count: 2)
        XCTAssertEqual(events.map(\.id), ["a", "b"])
        XCTAssertEqual(events[0].title, "wes")
        XCTAssertEqual(events[1].title, state.lastPathComponent)
    }

    func testFirstPollIsABaselineByDefault() throws {
        let (m, dir, state) = try makePlugin(script: """
        echo '{"id":"old","title":"x"}'
        if [ -f "$REDCAR_STATE_DIR/second" ]; then echo '{"id":"new","title":"y"}'; fi
        touch "$REDCAR_STATE_DIR/second"
        """)
        let first = TriggerSupervisor(manifest: m, pluginDirectory: dir, stateDirectory: state, config: [:])
        let status = expectation(description: "first run finished")
        first.onStatus = { if case .waiting = $0 { status.fulfill() } }
        first.onEvent = { XCTFail("baseline run must not fire: \($0.id)") }
        first.start()
        wait(for: [status], timeout: 5)
        first.stop()

        let second = TriggerSupervisor(manifest: m, pluginDirectory: dir, stateDirectory: state, config: [:])
        XCTAssertEqual(collect(second, count: 1).map(\.id), ["new"])
    }

    func testStreamRestartsAfterExit() throws {
        let (m, dir, state) = try makePlugin(script: """
        echo "{\\"id\\":\\"$$\\",\\"title\\":\\"pid\\"}"
        exit 1
        """, mode: .stream)
        let sup = TriggerSupervisor(manifest: m, pluginDirectory: dir, stateDirectory: state, config: [:])
        XCTAssertEqual(Set(collect(sup, count: 2, timeout: 8).map(\.id)).count, 2)
    }

    func testRejectsCommandsOutsideThePluginFolder() throws {
        var (m, dir, state) = try makePlugin(script: "true")
        m.trigger.command = ["../../bin/sh"]
        let sup = TriggerSupervisor(manifest: m, pluginDirectory: dir, stateDirectory: state, config: [:])
        XCTAssertNil(sup.resolveExecutable())
    }
}

final class ClaudeRunnerTests: XCTestCase {
    func testArguments() {
        let action = PluginManifest.Action(prompt: "x", workingDirectory: "/", allowedTools: ["Read", "Bash(gh pr *)"], permissionMode: "plan", model: "opus")
        XCTAssertEqual(ActionRunner.arguments(prompt: "Do it", action: action), [
            "-p", "Do it", "--output-format", "stream-json", "--verbose",
            "--allowedTools", "Read,Bash(gh pr *)", "--permission-mode", "plan", "--model", "opus",
        ])
    }

    func testStreamParser() {
        let initLine = ClaudeStreamParser.parse(line: #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-opus"}"#)
        XCTAssertEqual(initLine.sessionID, "s1")

        let assistant = ClaudeStreamParser.parse(line: #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking"},{"type":"tool_use","name":"Bash","input":{"command":"gh pr view 1"}}]}}"#)
        XCTAssertEqual(assistant.entries, [RunEntry(.text, "Looking"), RunEntry(.toolUse(name: "Bash"), "gh pr view 1")])

        let tool = ClaudeStreamParser.parse(line: #"{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":[{"type":"text","text":"boom"}]}]}}"#)
        XCTAssertEqual(tool.entries, [RunEntry(.toolResult(isError: true), "boom")])

        let result = ClaudeStreamParser.parse(line: #"{"type":"result","subtype":"success","is_error":false,"result":"Done","total_cost_usd":0.12,"session_id":"s1","permission_denials":[]}"#)
        XCTAssertEqual(result.finalResult, "Done")
        XCTAssertEqual(result.costUSD, 0.12)
        XCTAssertEqual(result.isError, false)

        XCTAssertEqual(ClaudeStreamParser.parse(line: #"{"type":"stream_event"}"#).entries, [])
    }

    @MainActor
    func testRunsAFakeClaudeAndWaitsForApproval() async throws {
        let root = try tempDir()
        let fake = root.appendingPathComponent("claude")
        try """
        #!/bin/sh
        echo '{"type":"system","subtype":"init","session_id":"abc"}'
        echo "{\\"type\\":\\"assistant\\",\\"message\\":{\\"content\\":[{\\"type\\":\\"text\\",\\"text\\":\\"cwd=$(pwd)\\"}]}}"
        echo "{\\"type\\":\\"assistant\\",\\"message\\":{\\"content\\":[{\\"type\\":\\"text\\",\\"text\\":\\"gh=$GH_CONFIG_DIR\\"}]}}"
        echo '{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"abc"}'
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let pluginDir = root.appendingPathComponent("plugins/p")
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let plugin = LoadedPlugin(folderName: "p", directory: pluginDir)
        plugin.manifest = PluginManifest(id: "p", name: "P", version: "1", trigger: .init(command: ["x"]),
                                         action: .init(prompt: "Hi {{event.title}}", workingDirectory: root.path,
                                                      env: ["GH_CONFIG_DIR": "~/gh/{{plugin.id}}"]))

        let runner = ActionRunner(paths: RedcarPaths(root: root))
        runner.claudePath = fake.path
        let run = try XCTUnwrap(runner.handle(event: PluginEvent(id: "1", title: "there"), from: plugin, config: [:]))
        XCTAssertEqual(run.status, .awaitingApproval)
        XCTAssertEqual(run.prompt, "Hi there")

        runner.approve(run)
        for _ in 0..<100 where !run.status.isFinished { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(run.status, .succeeded)
        XCTAssertEqual(run.sessionID, "abc")
        XCTAssertEqual(run.finalResult, "ok")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertTrue(run.entries.contains(RunEntry(.text, "gh=\(home)/gh/p")), "\(run.entries.map(\.text))")
        // pwd prints /private/var/...; Foundation's resolvingSymlinksInPath strips /private.
        let real = String(cString: realpath(root.path, nil)!)
        XCTAssertTrue(run.entries.contains(RunEntry(.text, "cwd=\(real)")), "\(run.entries.map(\.text))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("runs/\(run.id.uuidString).jsonl").path))
    }

    @MainActor
    func testMissingWorkingFolderFails() throws {
        let root = try tempDir()
        let plugin = LoadedPlugin(folderName: "p", directory: root)
        var action = PluginManifest.Action(prompt: "x", workingDirectory: "/definitely/not/here")
        action.autoRun = true
        plugin.manifest = PluginManifest(id: "p", name: "P", version: "1", trigger: .init(command: ["x"]), action: action)
        let runner = ActionRunner(paths: RedcarPaths(root: root))
        let run = try XCTUnwrap(runner.handle(event: PluginEvent(id: "1", title: "t"), from: plugin, config: [:]))
        XCTAssertEqual(run.status, .failed("Working folder /definitely/not/here does not exist"))
    }
}

final class PluginRegistryTests: XCTestCase {
    @MainActor
    func testHotLoadsAddedEditedAndRemovedPlugins() async throws {
        let paths = RedcarPaths(root: try tempDir())
        let registry = PluginRegistry(paths: paths, configStore: ConfigStore(paths: paths, secrets: MemorySecretStore()))
        registry.start()
        defer { registry.stop() }
        XCTAssertEqual(registry.plugins.count, 0)

        let dir = paths.plugins.appendingPathComponent("demo")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(name: String) throws {
            try """
            {"id":"demo","name":"\(name)","trigger":{"command":["/bin/sh","-c","true"]},
             "action":{"prompt":"p","workingDirectory":"/tmp"}}
            """.write(to: dir.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        }

        try write(name: "One")
        try await waitUntil { registry.plugins.first?.manifest?.name == "One" }
        XCTAssertTrue(registry.plugins[0].isRunning)

        try await Task.sleep(nanoseconds: 1_100_000_000) // mtime granularity
        try write(name: "Two")
        try await waitUntil { registry.plugins.first?.manifest?.name == "Two" }

        try "{".write(to: dir.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        try await waitUntil { registry.plugins.first?.problem != nil }
        XCTAssertFalse(registry.plugins[0].isRunning)

        try FileManager.default.removeItem(at: dir)
        try await waitUntil { registry.plugins.isEmpty }
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 6, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    @MainActor
    func testGroupsByCategoryWithOtherLast() throws {
        let paths = RedcarPaths(root: try tempDir())
        for (id, category) in [("b", "jira"), ("a", "GitHub"), ("c", nil), ("d", "Jira")] {
            let dir = paths.plugins.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: dir.appendingPathComponent("logo.png"))
            let logo = id == "d" ? "\"categoryIcon\":\"logo.png\"," : id == "a" ? "\"categoryIcon\":\"../d/logo.png\"," : ""
            let cat = logo + (category.map { "\"category\":\"\($0)\"," } ?? "")
            try """
            {"id":"\(id)","name":"\(id.uppercased())",\(cat)"trigger":{"command":["/bin/sh","-c","true"]},
             "action":{"prompt":"p","workingDirectory":"/tmp"}}
            """.write(to: dir.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        }
        let registry = PluginRegistry(paths: paths, configStore: ConfigStore(paths: paths, secrets: MemorySecretStore()))
        registry.reload()
        defer { registry.stop() }
        XCTAssertEqual(registry.categories.map(\.name), ["GitHub", "Jira", "jira", "Other"])
        XCTAssertEqual(registry.categories.first?.plugins.map(\.id), ["a"])
        XCTAssertNil(registry.categories[0].icon, "icons outside the plugin folder are ignored")
        XCTAssertEqual(registry.categories[1].icon?.lastPathComponent, "logo.png")
    }
}

final class ServiceLoginTests: XCTestCase {
    @MainActor
    func testLoginAndCheckRunFromTheCategory() async throws {
        let paths = RedcarPaths(root: try tempDir())
        let dir = paths.plugins.appendingPathComponent("gh")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func script(_ name: String, _ body: String) throws {
            let url = dir.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try script("login.sh", "echo opening browser\ntouch \"$REDCAR_STATE_DIR/ok\"\necho '{\"user\":\"cap\",\"repo\":\"r\",\"token\":\"no\",\"junk\":\"x\"}' > \"$REDCAR_LOGIN_CONFIG\"\n")
        try script("logout.sh", "rm \"$REDCAR_STATE_DIR/ok\"\n")
        try script("check.sh", "if [ -f \"$REDCAR_STATE_DIR/ok\" ]; then echo \"Signed in as $REDCAR_CONFIG_USER\"; else echo nope; exit 1; fi\n")
        try """
        {"id":"gh","name":"GH","category":"GitHub",
         "config":[{"key":"user","label":"User","default":"wes","shared":true},
                   {"key":"repo","label":"Repo"},
                   {"key":"token","label":"Token","type":"secret","shared":true}],
         "login":{"command":["./login.sh"],"check":["./check.sh"],"logout":["./logout.sh"]},
         "trigger":{"command":["/bin/sh","-c","true"]},"action":{"prompt":"p","workingDirectory":"/tmp"}}
        """.write(to: dir.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: paths.stateDirectory(for: "gh"), withIntermediateDirectories: true)

        let registry = PluginRegistry(paths: paths, configStore: ConfigStore(paths: paths, secrets: MemorySecretStore()))
        registry.reload()
        defer { registry.stop() }
        XCTAssertNil(registry.login(category: "Other"))
        let ctx = try XCTUnwrap(registry.login(category: "GitHub"))

        let before = await ServiceLogin.check(ctx)
        XCTAssertEqual(before, .signedOut("nope"))
        await registry.refreshLogin(category: "GitHub")
        XCTAssertFalse(registry.isSignedIn(category: "GitHub"))
        XCTAssertFalse(try XCTUnwrap(registry.plugin(id: "gh")).isRunning, "signed-out triggers don't run")
        let lines = LockedLines()
        let result = await ServiceLogin.login(ctx) { lines.append($0) }
        XCTAssertTrue(result.ok)
        XCTAssertEqual(lines.all, ["opening browser"])
        let after = await ServiceLogin.check(ctx)
        XCTAssertEqual(after, .signedIn("Signed in as wes"))

        try registry.applyDiscovered(result.discovered, category: "GitHub")
        let m = try XCTUnwrap(registry.plugin(id: "gh")?.manifest)
        let values = registry.configStore.resolvedValues(for: m)
        XCTAssertEqual(values["user"], "cap")
        XCTAssertEqual(values["repo"], "r")
        XCTAssertNil(values["token"], "logins can't set secrets")
        let check2 = await ServiceLogin.check(try XCTUnwrap(registry.login(category: "GitHub")))
        XCTAssertEqual(check2, .signedIn("Signed in as cap"))

        // check may report settings too; with onlyEmpty they never overwrite.
        try registry.configStore.save(["repo": ""], for: m)
        XCTAssertTrue(try registry.applyDiscovered(["user": "other", "repo": "r2"], category: "GitHub", onlyEmpty: true))
        let after2 = registry.configStore.resolvedValues(for: m)
        XCTAssertEqual(after2["user"], "cap")
        XCTAssertEqual(after2["repo"], "r2")
        XCTAssertFalse(try registry.applyDiscovered(["user": "cap"], category: "GitHub"), "no change, no restart")

        await registry.refreshLogin(category: "GitHub")
        XCTAssertTrue(registry.isSignedIn(category: "GitHub"))
        let gh = try XCTUnwrap(registry.plugin(id: "gh"))
        XCTAssertTrue(gh.isRunning)

        // Switching a trigger off is remembered by a fresh registry.
        registry.setEnabled(false, for: gh)
        XCTAssertFalse(gh.isRunning)
        let again = PluginRegistry(paths: paths, configStore: registry.configStore)
        again.reload()
        defer { again.stop() }
        XCTAssertEqual(again.plugin(id: "gh")?.enabled, false)

        // Log out forgets the sign-in, stops the triggers and keeps the settings.
        registry.setEnabled(true, for: gh)
        XCTAssertTrue(registry.canLogOut(category: "GitHub"))
        await registry.logOut(category: "GitHub")
        XCTAssertFalse(registry.isSignedIn(category: "GitHub"))
        XCTAssertFalse(gh.isRunning)
        XCTAssertEqual(registry.configStore.resolvedValues(for: m)["user"], "cap")
    }
}

final class LockedLines: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()
    func append(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
