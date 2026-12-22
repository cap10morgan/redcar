#if os(macOS)
import AppKit
import RedcarEngine
import RedcarModel

/// This Mac's own engine: one for the whole life of the app.
@MainActor
enum LocalEngine {
    private static var engine: Engine?
    private static var activity: (any NSObjectProtocol)?

    static var isRunning: Bool { engine != nil }

    static func start() -> Engine {
        if let engine { return engine }
        let storage = LaunchOptions.current.dataFolder.map(Storage.init(root:)) ?? .standard
        let new: Engine
        do {
            new = try Engine.standard(storage: storage, hostName: Host.current().localizedName ?? "This Mac", appVersion: Bundle.main.version)
        } catch {
            refuse(error.localizedDescription)
        }
        engine = new
        new.start()
        // A napping app would check late and miss its schedules. The Mac may still go to sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching for triggers and running agents")
        return new
    }

    /// Another copy has the folder, so there is nothing this one could show.
    private static func refuse(_ reason: String) -> Never {
        NSApplication.shared.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = reason
        alert.informativeText = "Two copies would undo each other’s changes and both start agents. Quit the other one first."
        alert.addButton(withTitle: "Quit")
        NSApplication.shared.activate()
        alert.runModal()
        exit(0)
    }

    static func shutdown() async {
        await engine?.shutdown()
        engine = nil
    }

    fileprivate static func client(deviceName: String?) throws -> any HostClient {
        guard let engine else { throw HostError("Redcar is quitting on this Mac.") }
        return engine.client(deviceName: deviceName)
    }
}

/// A paired device's connection to this Mac's engine. The link asks for one from any thread, so
/// this finds the engine on the main one, the first time it is needed.
actor EngineViewer: HostClient {
    private let deviceName: String?
    private var client: (any HostClient)?

    init(deviceName: String?) { self.deviceName = deviceName }

    private func connected() async throws -> any HostClient {
        if let client { return client }
        let new = try await LocalEngine.client(deviceName: deviceName)
        // Someone may have been quicker while this waited. One viewer must stay one viewer.
        if let client { return client }
        client = new
        return new
    }

    func updates() async -> AsyncStream<HostUpdate> {
        guard let client = try? await connected() else { return AsyncStream { $0.finish() } }
        return await client.updates()
    }

    func perform(_ command: HostCommand) async throws -> HostResult { try await connected().perform(command) }
}
#endif
