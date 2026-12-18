import XCTest
@testable import RedcarCore

final class PluginFormatTests: XCTestCase {
    static let manifestJSON = """
    {
      "id": "gh-review",
      "name": "Review requested",
      "category": "GitHub",
      "config": [
        {"key": "repo_path", "label": "Repo", "type": "path", "required": true},
        {"key": "token", "label": "Token", "type": "secret", "required": true},
        {"key": "max", "label": "Max", "type": "number", "default": 5},
        {"key": "draft", "label": "Drafts", "type": "bool", "default": false}
      ],
      "trigger": {"command": "./trigger.sh", "intervalSeconds": 3},
      "action": {"prompt": "Review {{event.url}}", "workingDirectory": "{{config.repo_path}}"}
    }
    """

    func testDecodesWithDefaults() throws {
        let m = try JSONDecoder().decode(PluginManifest.self, from: Data(Self.manifestJSON.utf8))
        XCTAssertEqual(m.schemaVersion, 1)
        XCTAssertEqual(m.category, "GitHub")
        XCTAssertEqual(m.version, "0.0.0")
        XCTAssertEqual(m.trigger.command, ["./trigger.sh"])
        XCTAssertEqual(m.trigger.mode, .poll)
        XCTAssertEqual(m.trigger.intervalSeconds, 15, "interval is clamped to 15s")
        XCTAssertFalse(m.trigger.fireOnFirstRun)
        XCTAssertFalse(m.action.autoRun)
        XCTAssertEqual(m.config[2].defaultValue, "5")
        XCTAssertEqual(m.config[3].defaultValue, "false")
        XCTAssertEqual(m.validate(), [])
    }

    func testValidationReportsProblems() {
        let m = PluginManifest(
            id: "Bad Id", name: " ", version: "1",
            config: [.init(key: "a-b", label: "x"), .init(key: "a-b", label: "y")],
            trigger: .init(command: []),
            action: .init(prompt: "", workingDirectory: "")
        )
        let problems = m.validate()
        XCTAssertTrue(problems.contains("id must be lowercase letters, digits and dashes"))
        XCTAssertTrue(problems.contains("name is empty"))
        XCTAssertTrue(problems.contains("trigger.command is empty"))
        XCTAssertTrue(problems.contains("config key \"a-b\" is repeated"))
    }

    func testLoadNamesMissingKey() throws {
        let dir = try tempDir()
        try #"{"id":"x","name":"X","trigger":{"command":["./t"]}}"#.write(to: dir.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try PluginManifest.load(fromPluginDirectory: dir)) { error in
            XCTAssertEqual("\(error)", "missing \"action\"")
        }
    }

    func testExampleManifestIsValid() throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/plugins/hello-world")
        let m = try PluginManifest.load(fromPluginDirectory: example)
        XCTAssertEqual(m.id, "hello-world")
    }

    func testEventParsing() throws {
        XCTAssertNil(try PluginEvent.parse(line: "   "))
        let e = try XCTUnwrap(PluginEvent.parse(line: #"{"id":"1","title":"T","data":{"pr":{"number":42,"labels":["a","b"]}}}"#))
        XCTAssertEqual(e.data?.value(at: ["pr", "number"])?.templateText, "42")
        XCTAssertEqual(e.data?.value(at: ["pr", "labels", "1"])?.templateText, "b")
        XCTAssertThrowsError(try PluginEvent.parse(line: "not json"))
        XCTAssertThrowsError(try PluginEvent.parse(line: #"{"id":"","title":"T"}"#))
    }

    func testTemplateNeverExposesSecrets() throws {
        let m = try JSONDecoder().decode(PluginManifest.self, from: Data(Self.manifestJSON.utf8))
        let event = PluginEvent(id: "1", title: "Fix it", url: "https://x/1", data: .object(["repo": .string("a/b")]))
        let t = PromptTemplate(event: event, config: ["repo_path": "/r", "token": "s3cret"], plugin: m, pluginDirectory: URL(fileURLWithPath: "/p"))
        XCTAssertEqual(
            t.render("{{event.title}} {{ event.url }} {{event.data.repo}} {{config.repo_path}} [{{config.token}}] [{{nope}}] {{plugin.dir}} {{unclosed"),
            "Fix it https://x/1 a/b /r [] [] /p {{unclosed"
        )
    }

    func testSeenStorePersistsAndCaps() throws {
        let dir = try tempDir()
        let store = SeenEventStore(stateDirectory: dir, limit: 2)
        XCTAssertFalse(store.exists)
        XCTAssertTrue(store.insert("a"))
        XCTAssertFalse(store.insert("a"))
        store.insert("b"); store.insert("c")
        store.save()
        let reloaded = SeenEventStore(stateDirectory: dir, limit: 2)
        XCTAssertTrue(reloaded.exists)
        XCTAssertFalse(reloaded.contains("a"))
        XCTAssertTrue(reloaded.contains("c"))
    }

    func testConfigStoreKeepsSecretsOutOfTheFile() throws {
        let paths = RedcarPaths(root: try tempDir())
        let store = ConfigStore(paths: paths, secrets: MemorySecretStore())
        let m = try JSONDecoder().decode(PluginManifest.self, from: Data(Self.manifestJSON.utf8))
        XCTAssertEqual(store.missingRequired(for: m).map(\.key), ["repo_path", "token"])
        try store.save(["repo_path": "~/code", "token": "s3cret"], for: m)
        let onDisk = try String(contentsOf: paths.configFile(for: m.id), encoding: .utf8)
        XCTAssertFalse(onDisk.contains("s3cret"))
        let values = store.resolvedValues(for: m)
        XCTAssertEqual(values["token"], "s3cret")
        XCTAssertEqual(values["max"], "5")
        XCTAssertFalse(values["repo_path"]!.hasPrefix("~"))
        XCTAssertEqual(store.missingRequired(for: m), [])
    }

    func testSharedFieldsBelongToTheCategory() throws {
        let paths = RedcarPaths(root: try tempDir())
        let store = ConfigStore(paths: paths, secrets: MemorySecretStore())
        func manifest(_ id: String) -> PluginManifest {
            PluginManifest(id: id, name: id, version: "1", category: "GitHub", config: [
                .init(key: "token", label: "Token", type: .secret, required: true, shared: true),
                .init(key: "org", label: "Org", shared: true),
                .init(key: "repo_path", label: "Repo", type: .path),
            ], trigger: .init(command: ["x"]), action: .init(prompt: "p", workingDirectory: "/"))
        }
        let a = manifest("a"), b = manifest("b")
        XCTAssertEqual(store.missingRequired(for: b).map(\.key), ["token"])
        try store.saveShared(["token": "t0k", "org": "acme"], fields: a.config, category: "GitHub")
        try store.save(["repo_path": "/r", "org": "ignored"], for: a)
        XCTAssertEqual(store.resolvedValues(for: b), ["token": "t0k", "org": "acme"])
        XCTAssertEqual(store.resolvedValues(for: a)["repo_path"], "/r")
        XCTAssertEqual(store.resolvedValues(for: a)["org"], "acme")
        XCTAssertEqual(store.missingRequired(for: b), [])
    }

    func testBundledPluginsUpdateOnlyUntouchedCopies() throws {
        let src = try tempDir(), dst = try tempDir()
        let fm = FileManager.default
        func write(_ text: String, _ path: String, in root: URL) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        func read(_ path: String) throws -> String { try String(contentsOf: dst.appendingPathComponent(path), encoding: .utf8) }

        try write("a1", "a/plugin.json", in: src)
        try write("b1", "b/plugin.json", in: src)
        try write("old", "legacy/plugin.json", in: dst)   // installed before markers existed
        try write("l2", "legacy/plugin.json", in: src)
        XCTAssertEqual(try BundledPlugins.install(from: src, into: dst).sorted(), ["a", "b", "legacy"])
        XCTAssertEqual(try read("legacy/plugin.json"), "l2")
        let backups = try fm.contentsOfDirectory(atPath: dst.appendingPathComponent(".backup").path)
        XCTAssertEqual(backups.count, 1)

        XCTAssertEqual(try BundledPlugins.install(from: src, into: dst), [], "nothing changed")

        try write("a2", "a/plugin.json", in: src)
        try write("b2", "b/plugin.json", in: src)
        try write("mine", "b/plugin.json", in: dst)       // the user edited b
        XCTAssertEqual(try BundledPlugins.install(from: src, into: dst), ["a"])
        XCTAssertEqual(try read("a/plugin.json"), "a2")
        XCTAssertEqual(try read("b/plugin.json"), "mine")
    }
}

func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("redcar-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
