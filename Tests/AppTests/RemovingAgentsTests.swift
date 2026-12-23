@testable import Redcar
import Foundation
import RedcarModel
import Testing

@MainActor @Suite struct RemovingAgentsTests {
    private func agent(_ state: Agent.State = .finished, days: Double = 10, _ change: (inout Agent) -> Void = { _ in }) -> Agent {
        var agent = Agent(title: "Fix the cart", reason: .person(device: nil), state: state, activity: "Done", projectPath: "/tmp/shop", workingPath: "/tmp/shop-x", unpushed: .init(files: 0, commits: 0))
        agent.updatedAt = .now.addingTimeInterval(-days * 24 * 3600)
        change(&agent)
        return agent
    }

    private func model(_ client: ScriptedHost) async -> AppModel {
        let model = AppModel()
        model.add(HostModel(info: client.info, isLocal: true, client: client))
        await eventually { model.hosts[0].connection == .connected }
        return model
    }

    @Test func whatIsNotSafeStaysAndIsSaid() async {
        let safe = [agent(), agent(.stopped)]
        let model = await model(ScriptedHost(safe + [
            agent { $0.unpushed = .init(files: 1, commits: 0) }, agent { $0.unpushed = .init(files: 0, commits: 0, isUnsure: true) },
            agent { $0.isScheduled = true }, agent { $0.unpushed = nil }, agent(.failed), agent(.waiting), agent(.working),
        ]))
        let host = model.hosts[0], all = Set(host.state.agents.map { AppModel.AgentRef(host: host.id, agent: $0.id) })
        let chosen = RemovalPlan(.chosen(all), age: .week, in: model)
        #expect(Set(chosen.going.map(\.agent.id)) == Set(safe.map(\.id)))
        #expect(chosen.reasons == [
            "3 aren’t finished or stopped", "Claude may come back to 1 by itself", "2 have work that isn’t pushed", "1 may have work that isn’t pushed",
        ])
        // Those that are still going were not asked about.
        #expect(RemovalPlan(.finished, age: .week, in: model).kept[.notOver] == 1)
        host.connection = .lost("Asleep")
        #expect(RemovalPlan(.chosen(all), age: .week, in: model).going.isEmpty)
    }

    @Test func onlyThoseOldEnoughAreMeant() async {
        let model = await model(ScriptedHost([agent(days: 0.1), agent(days: 2), agent(days: 8), agent(days: 40)]))
        #expect(Removal.Age.allCases.map { RemovalPlan(.finished, age: $0, in: model).going.count } == [4, 3, 2, 1])
    }

    @Test func whatHappensToFilesIsSaid() async {
        let host = ScriptedHost([agent(), agent { $0.workingPath = $0.projectPath }]), model = await model(host)
        let both = RemovalPlan(.finished, age: .week, in: model)
        #expect(both.summary(deletingWorktrees: false) == "2 agents go away with their conversations. Files they changed stay as they are.")
        #expect(both.summary(deletingWorktrees: true) == "2 agents go away with their conversations. 1 worktree folder is deleted, with files in it that git ignores. Files of agents without a worktree stay as they are.")
        await host.send(.agentRemoved(model.hosts[0].state.agents[1].id))
        await eventually { model.hosts[0].state.agents.count == 1 }
        #expect(RemovalPlan(.finished, age: .week, in: model).summary(deletingWorktrees: true) == "1 agent goes away with its conversation. 1 worktree folder is deleted, with files in it that git ignores.")
        // The switch is hidden then, but may still be on.
        await host.send(.agent(agent { $0.workingPath = $0.projectPath }))
        await host.send(.agentRemoved(model.hosts[0].state.agents[0].id))
        await eventually { model.hosts[0].state.agents.count == 1 && !model.hosts[0].state.agents[0].hasOwnWorktree }
        #expect(RemovalPlan(.finished, age: .week, in: model).summary(deletingWorktrees: true).hasSuffix("Files they changed stay as they are."))
    }

    /// Something was committed after the sheet was opened, and git refuses to delete one worktree.
    @Test func eachIsLookedAtAgainRightBefore() async {
        let fine = agent(), changed = agent { $0.isScheduled = true }, refused = agent()
        let client = ScriptedHost([fine, changed, refused]) { command in
            if case .remove(refused.id, _) = command { throw HostError("It has work that isn’t pushed.") }
            return nil
        }
        let host = await connected(client)
        #expect(await host.remove([fine.id, changed.id, refused.id], deletingWorktrees: true) == [fine.id])
        #expect(await client.commands == [.remove(fine.id, deletingWorktree: true), .remove(refused.id, deletingWorktree: true)])
        #expect(host.problem == "2 agents weren’t removed. It has work that isn’t pushed.")
    }
}
