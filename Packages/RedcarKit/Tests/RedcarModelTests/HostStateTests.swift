import Foundation
import RedcarModel
import Testing

@Suite struct HostStateTests {
    private let host = HostInfo(id: UUID(), name: "Studio", appVersion: "1.0")

    @Test func updatesReplaceById() {
        var state = HostState(host: host)
        var agent = Agent(title: "A", reason: .person(device: nil), state: .working, activity: "Reading", projectPath: "/tmp/p")
        state.apply(.agent(agent))
        agent.activity = "Editing"
        state.apply(.agent(agent))
        #expect(state.agents.map(\.activity) == ["Editing"])
        state.apply(.agentRemoved(agent.id))
        #expect(state.agents.isEmpty)
    }

    @Test func recentIsNewestFirstAndBounded() {
        var state = HostState(host: host)
        for i in 0..<(HostState.recentLimit + 5) { state.apply(.activity(Activity(kind: .fired, text: "\(i)"))) }
        #expect(state.recent.count == HostState.recentLimit)
        #expect(state.recent.first?.text == "\(HostState.recentLimit + 4)")
    }

    @Test func commandsSurviveTheWire() throws {
        let trigger = Trigger(name: "t", when: .agent(.init(moment: .asks, about: "what next")), then: .reply(text: "Post the top 6"))
        let commands: [HostCommand] = [
            .saveTrigger(trigger), .reply(UUID(), .answers(["Tea?": ["Yes"]]), requestID: "r"),
            .reply(UUID(), .text("hi", images: [Data([1, 2])]), requestID: nil), .writeSummaryNow,
        ]
        let data = try JSONEncoder().encode(commands)
        #expect(try JSONDecoder().decode([HostCommand].self, from: data) == commands)
    }
}
