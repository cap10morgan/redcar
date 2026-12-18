import XCTest
@testable import RedcarCore

final class RedcarPathsTests: XCTestCase {
    func testPluginsDirectoryLivesInsideApplicationSupport() {
        XCTAssertEqual(RedcarPaths.applicationSupport.lastPathComponent, "Redcar")
        XCTAssertEqual(RedcarPaths.plugins.lastPathComponent, "plugins")
        XCTAssertEqual(
            RedcarPaths.plugins.deletingLastPathComponent().standardizedFileURL,
            RedcarPaths.applicationSupport.standardizedFileURL
        )
    }
}
