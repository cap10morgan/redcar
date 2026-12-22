@testable import Redcar
import Foundation
import RedcarModel
import Testing

@MainActor @Suite struct ScheduledAgentTests {
    @Test func aFinishedAgentThatComesBackCanBeStoppedAndIsNotPutAway() {
        var agent = testAgent(.finished)
        agent.updatedAt = .distantPast
        #expect(!agent.canStop && !agent.comesBack && AgentGroups.isOld(agent, now: .now))
        agent.isScheduled = true
        #expect(agent.canStop && agent.comesBack && !AgentGroups.isOld(agent, now: .now))
        agent.state = .working
        #expect(!agent.comesBack)
    }

    @Test(arguments: ["this branch’s own Claude Code settings", "this project’s own Claude Code settings", "Bash"]) func aNoToAFoldersSettingsIsForTheNextStart(tool: String) {
        #expect(Agent.Permission(tool: tool, detail: "").isForFolder == (tool != "Bash"))
    }
}
