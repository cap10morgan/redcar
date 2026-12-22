@testable import Redcar
import Foundation
import RedcarModel
import Testing

@Suite struct TryingOutTests {
    @Test func everyWayOfTryingRedcarHasChoicesOfItsOwn() {
        #expect(LaunchOptions(arguments: ["Redcar"]).defaultsName == nil)
        let names = [["--demo"], ["--demo-empty"], ["--data", "/tmp/x"]].map { LaunchOptions(arguments: ["Redcar"] + $0).defaultsName }
        #expect(names.allSatisfy { $0 != nil && $0 != Bundle.main.bundleIdentifier })
    }

    @MainActor @Test func testsLeaveTheRealChoicesAlone() {
        UserDefaults.redcar.set("x", forKey: "chosenHost")
        #expect(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["chosenHost"] as? String != "x")
        UserDefaults.redcar.removeObject(forKey: "chosenHost")
    }

    @Test func startersThatAreOffAreNobodysOwnTriggers() {
        var state = HostState(host: HostInfo(id: UUID(), name: "Studio", appVersion: "1"), triggers: StarterTriggers.make().map { TriggerStatus(trigger: $0) })
        #expect(!state.hasOwnTrigger)
        state.triggers[0].trigger.isOn = true
        #expect(state.hasOwnTrigger)
        #expect(OverviewWords.off(5, besidesOthers: false) == "5 triggers are off" && OverviewWords.off(5, besidesOthers: true) == "5 more triggers are off")
        #expect(OverviewWords.off(1, besidesOthers: false) == "1 trigger is off" && OverviewWords.off(1, besidesOthers: true) == "1 more trigger is off")
    }
}
