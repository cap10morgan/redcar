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

    func testFirstMessageRunsSkill() {
        XCTAssertEqual(TriggerCreator.firstMessage(), "/create-redcar-trigger")
        XCTAssertEqual(TriggerCreator.firstMessage(editing: "jira-in-progress"), "/create-redcar-trigger edit jira-in-progress")
    }

    func testInstallSkillWritesProjectSkillAndPluginsFolder() throws {
        let creator = TriggerCreator(supportDirectory: dir)
        try creator.installSkill(contents: "hello")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(".claude/skills/create-redcar-trigger/SKILL.md")), "hello")
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("plugins").path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }
}
