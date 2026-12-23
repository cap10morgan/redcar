#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct TriggerWriterTests {
    private let projects = [Project(path: "/code/web", isGitRepository: true), Project(path: "/code/api", isGitRepository: true)]

    private func written(_ changes: [String: Any] = [:]) throws -> Result<String, HostError> {
        var object: [String: Any] = [
            "name": "Implement tickets", "event": "jira", "query": "assignee = currentUser()", "action": "startAgent", "text": "Do {{key}}", "notes": [String](),
        ]
        object.merge(changes) { $1 }
        return .success(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
    }

    private func draft(_ claude: StubClaude, revising: Trigger? = nil, projects: [Project]? = nil, triggers: [Trigger] = [], settings: HostSettings = .init()) async throws -> TriggerDraft {
        try await TriggerWriter(claude: claude).draft("When it happens, do it", revising: revising, projects: projects ?? self.projects, triggers: triggers, settings: settings)
    }

    private func plan(_ draft: TriggerDraft) throws -> AgentPlan {
        guard case .startAgent(let plan) = draft.trigger.then else { throw HostError("Not an agent") }
        return plan
    }

    @Test func usesTheUsersDefaultsUnlessToldOtherwise() async throws {
        let settings = HostSettings(defaultModel: "opus", defaultEffort: .high, defaultPermissionMode: .auto, defaultUsesWorktree: false)
        let plain = try await draft(StubClaude(written(["project": "p2"])), settings: settings)
        #expect(!plain.trigger.isOn)
        #expect(plain.trigger.when == .jira(query: "assignee = currentUser()"))
        #expect(try plan(plain) == AgentPlan(prompt: "Do {{key}}", projectPath: "/code/api", model: "opus", effort: .high, permissionMode: .auto, usesWorktree: false))
        #expect(plain.notes.isEmpty)
        let told = try plan(await draft(StubClaude(written(["permissionMode": "plan", "asksFirst": true, "ownWorktree": true, "model": "haiku"])), settings: settings))
        #expect(told.permissionMode == .plan && told.asksFirst && told.usesWorktree && told.model == "haiku")
    }

    @Test func leavesTheProjectToBeFoundUnlessOneIsNamed() async throws {
        for projects in [projects, [projects[0]], []] {
            let open = try await draft(StubClaude(written()), projects: projects)
            #expect(try plan(open).projectPath.isEmpty && open.notes.isEmpty)
        }
        let named = try StubClaude(written(["repository": " acme/tools "]))
        #expect(try await plan(draft(named)).projectPath == "acme/tools")
        #expect(named.calls.count == 1 && named.calls[0].schema.contains(#""repository":{"#))
        #expect(try await plan(draft(StubClaude(written(["project": "p1", "repository": ""])))).projectPath == "/code/web")
    }

    @Test func workOnPullRequestsCanGoBackToWhoMadeThem() async throws {
        let github: [String: Any] = ["event": "github", "query": "is:pr author:@me status:failure", "text": "Fix {{url}}"]
        func told(_ changes: [String: Any], revising: Trigger? = nil) async throws -> AgentPlan {
            try await plan(draft(StubClaude(written(github.merging(changes) { $1 })), revising: revising))
        }
        #expect(try await told(["goesToAuthor": true]).goesToAuthor)
        #expect(try await !told([:]).goesToAuthor)
        // What the sentence doesn't touch stays, and asking first rules it out.
        let old = Trigger(name: "Fix", when: .github(query: "is:pr"), then: .startAgent(AgentPlan(prompt: "x", projectPath: "", goesToAuthor: true)))
        #expect(try await told([:], revising: old).goesToAuthor)
        #expect(try await !told(["asksFirst": true], revising: old).goesToAuthor)
        #expect(try await !told(["event": "jira", "query": "a = b"], revising: old).goesToAuthor)
        let context = WrittenTrigger.Context(projects: [], triggers: [], settings: .init())
        #expect(WrittenTrigger(old, context).goesToAuthor == true)
        // Someone put these together by hand, which is no mistake of Claude's.
        let planning = Trigger(name: "Plan", when: old.when, then: .startAgent(AgentPlan(prompt: "x", projectPath: "", permissionMode: .plan, goesToAuthor: true)))
        #expect(try await told(["goesToAuthor": true, "permissionMode": "plan"], revising: planning).goesToAuthor)
        // Left over from another kind of event, it is nothing Claude has to keep.
        #expect(WrittenTrigger(Trigger(name: "Do", when: .jira(query: "a = b"), then: old.then), context).goesToAuthor == false)
    }

    @Test func schedulesAndScripts() async throws {
        let morning = try await draft(StubClaude(written(["event": "schedule", "time": "08:30", "weekdays": ["mon", "fri", "sun"], "action": "morningSummary"])))
        #expect(morning.trigger.when == .schedule(.init(hour: 8, minute: 30, weekdays: [1, 2, 6])))
        #expect(morning.trigger.then == .morningSummary)
        let script = try await draft(StubClaude(written(["event": "script", "script": "echo", "everyMinutes": 5, "action": "notify", "text": "{{title}}"])))
        #expect(script.trigger.when == .command(script: "echo", everySeconds: 300))
    }

    @Test func sendsMistakesBackOnce() async throws {
        let claude = try StubClaude(written(["action": "reply"]), written())
        #expect(try await plan(draft(claude)).prompt == "Do {{key}}")
        #expect(claude.calls.count == 2)
        #expect(claude.calls[1].prompt.contains("There is no agent to reply to here."))
        let hopeless = try StubClaude(written(["action": "reply"]))
        await #expect(throws: HostError.self) { try await draft(hopeless) }
        #expect(hopeless.calls.count == 2)
    }

    @Test(arguments: [
        ["query": ""], ["query": #"status = "Open"#], ["query": "(a = b"], ["query": "a = b ORDER BY c"], ["query": "status CHANGED TO Done"],
        ["event": "github", "query": "author:@me"], ["event": "schedule", "time": "25:00", "weekdays": ["mon"], "text": "x"],
        ["event": "schedule", "time": "8:30", "weekdays": [String](), "text": "x"], ["event": "script", "script": "echo", "everyMinutes": 0],
        ["action": "morningSummary"], ["text": " "], ["text": "Do {{repo}}"], ["text": "Do {{status}}"], ["project": "p9"], ["fromTrigger": "t1"],
        ["repository": "tools"], ["repository": "https://github.com/acme/tools"], ["project": "p1", "repository": "acme/tools"],
        ["goesToAuthor": true], ["event": "github", "query": "is:pr", "goesToAuthor": true, "asksFirst": true],
        ["event": "github", "query": "is:pr", "goesToAuthor": true, "permissionMode": "plan"],
    ] as [[String: any Sendable]])
    func noticesMistakes(changes: [String: any Sendable]) throws {
        let trigger = try JSONDecoder().decode(WrittenTrigger.self, from: Data(try written(changes).get().utf8))
        #expect(!trigger.problems(.init(projects: projects, triggers: [], settings: .init())).isEmpty)
    }

    @Test func quotedWordsInJQLAreNotMistakes() throws {
        let trigger = try JSONDecoder().decode(WrittenTrigger.self, from: Data(try written(["query": #"summary ~ "what was changed (order by x" AND a = 'b'"#]).get().utf8))
        #expect(trigger.problems(.init(projects: [], triggers: [], settings: .init())).isEmpty)
    }

    @Test func revisingKeepsWhatWasNotMentioned() async throws {
        let old = Trigger(name: "Old", isOn: true, when: .jira(query: "a = b"), then: .startAgent(AgentPlan(prompt: "Do it", projectPath: "/gone", model: "opus", effort: .max, asksFirst: true)))
        let claude = try StubClaude(written(["query": "c = d", "project": "p3"]))
        let new = try await draft(claude, revising: old, triggers: [old])
        #expect(new.trigger.id == old.id && new.trigger.createdAt == old.createdAt && !new.trigger.isOn)
        #expect(new.trigger.when == .jira(query: "c = d"))
        #expect(try plan(new) == AgentPlan(prompt: "Do {{key}}", projectPath: "/gone", model: "opus", effort: .max, asksFirst: true))
        #expect(claude.calls[0].prompt.contains("\"query\" : \"a = b\""))
        #expect(claude.calls[0].prompt.contains("Existing triggers:\n(none)"))
        // A folder that is no project any more can still be kept.
        #expect(claude.calls[0].prompt.contains("p3: gone (/gone)") && claude.calls[0].prompt.contains("\"project\" : \"p3\""))
    }

    @Test(arguments: [
        ("/code/api", #""project" : "p2""#, ["project": "p2"], "/code/api"),
        ("/code/api", #""project" : "p2""#, [:], ""),
        ("/code/api", #""project" : "p2""#, ["repository": "acme/tools"], "acme/tools"),
        ("acme/tools", #""repository" : "acme/tools""#, ["repository": "acme/tools"], "acme/tools"),
        ("acme/tools", #""repository" : "acme/tools""#, [:], ""),
        ("", #""text" : "Do it""#, [:], ""),
    ])
    func revisingShowsThePlaceAndTakesWhatClaudeMakesOfIt(before: String, shown: String, answer: [String: String], after: String) async throws {
        let old = Trigger(name: "Old", when: .jira(query: "a = b"), then: .startAgent(AgentPlan(prompt: "Do it", projectPath: before)))
        let claude = try StubClaude(written(answer))
        #expect(try await plan(draft(claude, revising: old)).projectPath == after)
        #expect(claude.calls[0].prompt.contains(shown))
    }

    @Test func aScriptMayTellMoreThanATitle() async throws {
        let script = try await draft(StubClaude(written(["event": "script", "script": "echo", "everyMinutes": 5, "text": "Look at {{key}} in {{repo}}"])))
        #expect(try plan(script).prompt == "Look at {{key}} in {{repo}}")
    }

    @Test func revisingAStandingAnswerKeepsItsScope() async throws {
        let deleted = UUID()
        let old = Trigger(name: "Old", when: .agent(.init(moment: .asks, about: "Asks", example: "Well?", fromTrigger: deleted)), then: .reply(text: "Yes"))
        let new = try await draft(StubClaude(written(["event": "agentAsks", "about": "Asks", "action": "reply", "text": "No"])), revising: old)
        #expect(new.trigger.when == old.when)
        let changed = try await draft(StubClaude(written(["event": "agentAsks", "about": "Asks more", "action": "reply", "text": "No"])), revising: old)
        #expect(changed.trigger.when == .agent(.init(moment: .asks, about: "Asks more", fromTrigger: deleted)))
    }

    @Test func pointsAtExistingTriggers() async throws {
        let review = StarterTriggers.make()[1]
        let claude = try StubClaude(written(["event": "agentAsks", "about": "Asks", "fromTrigger": "t1", "action": "reply", "text": "Yes"]))
        #expect(try await draft(claude, triggers: [review]).trigger.when == .agent(.init(moment: .asks, about: "Asks", fromTrigger: review.id)))
        #expect(claude.calls[0].schema.contains(#""fromTrigger":{"enum":["t1",null]"#))
        #expect(claude.calls[0].prompt.contains("review-requested:@me; starts an agent with “"))
        // Without its words Claude makes up how they differ.
        let reply = Trigger(name: "Post them", isOn: true, when: asking("what next"), then: .reply(text: "Post your 6 most important findings"))
        let other = try StubClaude(written())
        _ = try await draft(other, triggers: [reply])
        #expect(other.calls[0].prompt.contains("Agent asks: what next; replies to the agent “Post your 6 most important findings”; on"))
        let noted = try await draft(StubClaude(written(["notes": ["t1 already does this in p2, not t9."], "project": "p2"])), triggers: [review])
        #expect(noted.notes == ["“\(review.name)” already does this in api, not t9."])
    }

    // MARK: Standing answers

    @Test(arguments: [
        ("The agent asks whether to run the tests.", "whether to run the tests"), ("When an agent asks which size", "which size"),
        ("Whether a discount is a percentage", "whether a discount is a percentage"), ("what to do\nnext", "what to do next"), ("API keys", "API keys"),
    ])
    func descriptionsCompleteTheSentence(about: String, phrase: String) {
        #expect(WrittenTrigger.phrase(about) == phrase)
    }

    private func agent(_ source: Trigger.ID) -> Agent {
        Agent(title: "Review", reason: .trigger(id: source, name: "R", event: "", url: nil), state: .waiting, activity: "", projectPath: "/p")
    }

    @Test func standingAnswersAreOnAndLimitedToTheSameSource() async throws {
        let source = UUID()
        let claude = StubClaude(.success(#"{"name":"After a review, post it","about":"The agent asks what next."}"#))
        let draft = try await TriggerWriter(claude: claude).draftStandingAnswer(to: "What next?", agent: agent(source), answer: "Post it")
        #expect(draft.trigger.isOn)
        #expect(draft.trigger.when == .agent(.init(moment: .asks, about: "what next", example: "What next?", fromTrigger: source)))
        #expect(draft.trigger.then == .reply(text: "Post it"))
    }

    @Test func withoutClaudeOnlyTheSameQuestionIsAnswered() async throws {
        let draft = try await TriggerWriter(claude: StubClaude(.failure(HostError("Offline")))).draftStandingAnswer(to: "What next?", agent: agent(UUID()), answer: "Post it")
        guard case .agent(let condition) = draft.trigger.when else { Issue.record("Not about an agent"); return }
        #expect(condition.about == nil && condition.example == "What next?")
        #expect(draft.notes.first?.contains("Offline") == true)
    }
}
#endif
