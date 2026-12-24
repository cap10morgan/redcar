@testable import Redcar
import AppKit
import RedcarModel
import SwiftUI

/// A Mac that does as the test says. It notes every command.
actor ScriptedHost: HostClient {
    typealias Answer = @Sendable (HostCommand) async throws -> HostResult?

    nonisolated let info = HostInfo(id: UUID(), name: "Studio", appVersion: "1.0")
    private(set) var commands: [HostCommand] = []
    /// Those of `commands` that were answered, not refused.
    private(set) var answered: [HostCommand] = []
    private var state: HostState
    private var answer: Answer
    private var listeners: [AsyncStream<HostUpdate>.Continuation] = []

    /// Nil from `answer` means `.done`.
    init(_ agents: [Agent] = [], answer: @escaping Answer = { _ in nil }) {
        state = HostState(host: info, agents: agents, services: [.init(service: .claude, condition: .ready(account: "2"))], projects: [Project(path: "/tmp/shop", isGitRepository: true)])
        self.answer = answer
    }

    func updates() -> AsyncStream<HostUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: HostUpdate.self)
        continuation.yield(.state(state))
        listeners.append(continuation)
        return stream
    }

    func send(_ update: HostUpdate) {
        state.apply(update)
        for listener in listeners { listener.yield(update) }
    }

    func change(_ answer: @escaping Answer) { self.answer = answer }

    func perform(_ command: HostCommand) async throws -> HostResult {
        commands.append(command)
        let result = try await answer(command) ?? .done
        answered.append(command)
        return result
    }
}

func testAgent(_ state: Agent.State = .finished, _ kind: Agent.Request.Kind? = nil, title: String = "Fix the cart") -> Agent {
    Agent(title: title, reason: .person(device: nil), state: state, activity: "Reading", request: kind.map { .init(kind: $0) }, projectPath: "/tmp/shop")
}

@MainActor
func connected(_ client: ScriptedHost) async -> HostModel {
    let host = HostModel(info: client.info, isLocal: true, client: client)
    host.start()
    await eventually { host.connection == .connected }
    return host
}

/// Waits for something to become true, for at most a few seconds.
@MainActor
@discardableResult
func eventually(within limit: Duration = .seconds(5), _ isTrue: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if await isTrue() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await isTrue()
}

/// A real window, out of sight.
@MainActor
final class TestWindow {
    let window: NSWindow
    let host: HostModel
    let model = AppModel()
    let shell = ShellModel()

    init(_ client: ScriptedHost, size: CGSize = .init(width: 1000, height: 700), @ViewBuilder content: (HostModel) -> some View) {
        host = HostModel(info: client.info, isLocal: true, client: client)
        window = NSWindow(contentRect: .init(origin: .init(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        model.add(host)
        let controller = NSHostingController(rootView: content(host).frame(maxWidth: .infinity, maxHeight: .infinity).environment(model).environment(shell).environment(DevicesModel()))
        controller.sizingOptions = []
        window.contentViewController = controller
        window.setContentSize(size)
        window.orderBack(nil)
        window.setFrameOrigin(.init(x: -20_000, y: -20_000))
    }

    func settle(_ seconds: Double) async {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Waits until `value` has stayed the same for a while, for at most `limit` seconds, and returns it. A slow machine
    /// needs longer than any fixed time to lay everything out, and gets many looks at it, not just the time.
    @discardableResult
    func rest<Value: Equatable>(within limit: Double = 20, _ value: () -> Value) async -> Value {
        let end = Date.now.addingTimeInterval(limit)
        var last = value(), same = 0
        while same < 20, Date.now < end {
            await settle(0.02)
            let now = value()
            (last, same) = (now, now == last ? same + 1 : 0)
        }
        return last
    }

    /// Those in the toolbar included.
    func views<V: NSView>(_ type: V.Type) -> [V] {
        func all(in view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return (window.contentView?.superview).map(all) ?? []
    }

    func waitFor<V: NSView>(_ type: V.Type, where isRight: (V) -> Bool = { _ in true }) async -> V? {
        await eventually {
            window.contentView?.layoutSubtreeIfNeeded()
            return views(type).contains(where: isRight)
        }
        return views(type).first(where: isRight)
    }

    /// Return without Shift, also if someone at this Mac just pressed Shift: the message box asks for the app's latest
    /// event, which can be theirs.
    static func pressReturn(in view: NSTextView) async {
        func isShifted() -> Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) == true }
        if isShifted() {
            changeKeys(to: [])
            await eventually { !isShifted() }
        }
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    private static func changeKeys(to modifiers: NSEvent.ModifierFlags) {
        guard let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    func click(_ point: CGPoint) { Self.click(point, in: window) }

    /// Also in a sheet.
    static func click(_ point: CGPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
        }
    }

    func close() {
        host.stop()
        window.close()
    }
}
