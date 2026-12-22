@testable import Redcar
import Foundation
import RedcarLink
import RedcarModel
import Synchronization
import Testing

/// Refuses until told otherwise, like a person who cancels the Keychain's question.
private final class RefusingStore: IdentityStore {
    let asked = Mutex(0), refuses = Mutex(true)

    func identity() throws -> DeviceIdentity {
        asked.withLock { $0 += 1 }
        if refuses.withLock({ $0 }) { throw LinkError.identity("The Keychain said no.") }
        return DeviceIdentity()
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DevicesTests {
    private func eventually(_ test: () -> Bool) async throws {
        while !test() { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aRefusedKeyIsAskedForAgainOnlyWhenThePersonSaysSo() async throws {
        let store = RefusingStore(), app = AppModel(), devices = DevicesModel()
        let link = LinkController(identityStore: store, file: FileManager.default.temporaryDirectory.appending(path: "redcar-\(UUID().uuidString).json"))
        link.start(app: app, devices: devices, localClient: nil, info: HostInfo(id: UUID(), name: "Studio", appVersion: "1.0"))
        try await eventually { devices.tryAgain != nil }
        #expect(devices.problem == "The Keychain said no.")
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.asked.withLock { $0 } == 1)

        devices.tryAgain?()
        try await eventually { store.asked.withLock { $0 } == 2 && devices.tryAgain != nil }

        store.refuses.withLock { $0 = false }
        devices.tryAgain?()
        try await eventually { store.asked.withLock { $0 } == 3 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(devices.tryAgain == nil && devices.problem == nil)
        _ = link
    }

    @Test(arguments: [LaunchOptions.Demo.full, .empty]) func theDemoAnswersEveryButton(_ demo: LaunchOptions.Demo) async throws {
        let devices = DevicesModel()
        devices.playDemo(demo)
        #expect(!devices.addresses.isEmpty && devices.allowed.isEmpty == (demo == .empty))
        devices.setAcceptingDevices(false)
        devices.answerIncoming(false)
        devices.setAcceptingDevices(true)
        #expect(devices.isAcceptingDevices)
        try await eventually { devices.incoming != nil }
        devices.answerIncoming(true)
        #expect(!devices.isAcceptingDevices && devices.allowed.last?.isConnected == true)
        devices.pairWithAddress("studio")
        #expect(devices.pairing == .connecting(name: "studio"))
        #expect(DemoHost.sampleState().settings.allowsDevices)
    }

    @Test func closingOneOfTwoScreensStopsNothing() {
        let devices = DevicesModel(), window = UUID(), settings = UUID()
        var isLooking = false, isAccepting = true
        devices.setLookingForMacs = { isLooking = $0 }
        devices.setAcceptingDevices = { isAccepting = $0 }
        devices.appeared(window)
        devices.appeared(settings)
        devices.disappeared(settings)
        #expect(isLooking && isAccepting)
        devices.disappeared(window)
        #expect(!isLooking && !isAccepting)
    }
}
