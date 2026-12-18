import XCTest
@testable import RedcarCore

final class TriggerCreatorTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testShellQuoteEscapesSingleQuotes() {
        XCTAssertEqual(TriggerCreator.shellQuote("it's"), "'it'\\''s'")
    }

    func testCommandRunsSkillFromSupportDirectory() {
        let creator = TriggerCreator(supportDirectory: URL(fileURLWithPath: "/tmp/Red car"))
        XCTAssertEqual(creator.shellCommand(), "cd '/tmp/Red car' && 'claude' '/create-redcar-trigger'")
        XCTAssertEqual(creator.shellCommand(editing: "jira-in-progress"),
                       "cd '/tmp/Red car' && 'claude' '/create-redcar-trigger edit jira-in-progress'")
    }

    func testInstallSkillWritesProjectSkillAndPluginsFolder() throws {
        let creator = TriggerCreator(supportDirectory: dir)
        try creator.installSkill(contents: "hello")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(".claude/skills/create-redcar-trigger/SKILL.md")), "hello")
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("plugins").path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testLaunchScriptIsExecutable() throws {
        let url = try TriggerCreator(supportDirectory: dir).writeLaunchScript()
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o700)
        XCTAssertTrue(try String(contentsOf: url).contains("/create-redcar-trigger"))
    }
}
