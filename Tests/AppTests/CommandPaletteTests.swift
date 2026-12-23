@testable import Redcar
import AppKit
import RedcarModel
import SwiftUI
import Testing

@MainActor @Suite(.serialized) struct CommandPaletteTests {
    /// Agents come and go while it is open.
    @Test func returnOpensWhatIsMarkedNow() async throws {
        final class Opened { var all: [AppModel.AgentRef] = [] }
        let old = testAgent(.finished, title: "Fix the cart"), new = testAgent(.waiting, .plan("Ship it."), title: "Fix the map")
        let client = ScriptedHost([old]), opened = Opened()
        let window = TestWindow(client, size: .init(width: 560, height: 400)) { _ in
            CommandPalette { if case .open(let agent) = $0 { opened.all.append(agent) } }
        }
        defer { window.close() }
        func field() -> NSTextField? { window.views(NSTextField.self).first(where: \.isEditable) }
        await eventually { field() != nil && window.host.state.agents.count == 1 }
        let found = try #require(field())
        window.window.makeFirstResponder(found)
        let editor = try #require(found.currentEditor() as? NSTextView)
        editor.insertText("fix", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle(0.4)
        await client.send(.agent(new))
        await eventually { window.host.state.agents.count == 2 }
        await window.settle(0.4)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await eventually { !opened.all.isEmpty }
        #expect(opened.all.map(\.agent) == [new.id])
    }
}
