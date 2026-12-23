@testable import Redcar
import AppKit
import SwiftUI
import Testing

@MainActor @Suite(.serialized) struct SidebarTests {
    /// Every row, also Devices, which stands apart from the others.
    @Test func everyRowOpensItsScreen() async throws {
        let window = TestWindow(ScriptedHost([testAgent()])) { _ in RootView() }
        defer { window.close() }
        for screen in AppModel.Screen.allCases {
            window.model.screen = screen == .overview ? .agents : .overview
            await window.rest { window.window.title }
            let (table, row) = try #require(await row(of: screen, in: window))
            table.selectRowIndexes([row], byExtendingSelection: false)
            #expect(await eventually { window.model.screen == screen }, "\(screen)")
            #expect(await eventually { window.window.title == screen.title }, "\(screen)")
        }
    }

    @Test func theOpenScreenIsMarked() async throws {
        let window = TestWindow(ScriptedHost([testAgent()])) { _ in RootView() }
        defer { window.close() }
        for screen in AppModel.Screen.allCases {
            window.model.screen = screen
            await window.rest { window.window.title }
            let (table, row) = try #require(await row(of: screen, in: window))
            #expect(await eventually { table.selectedRow == row }, "\(screen)")
        }
    }

    /// The rows are in the order of the screens. The start of a section is a row of no height.
    private func row(of screen: AppModel.Screen, in window: TestWindow) async -> (NSTableView, Int)? {
        func rows(_ table: NSTableView) -> [Int] { (0..<table.numberOfRows).filter { table.rect(ofRow: $0).height > 0 } }
        let screens = AppModel.Screen.allCases
        guard let table = await window.waitFor(NSTableView.self, where: { rows($0).count == screens.count }), let place = screens.firstIndex(of: screen) else { return nil }
        return (table, rows(table)[place])
    }
}
