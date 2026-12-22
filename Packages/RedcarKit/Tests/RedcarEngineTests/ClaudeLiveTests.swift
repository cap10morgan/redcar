#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// The same engine with the real Claude Code and the real account, so these cost a little money and
/// only run when asked for: `REDCAR_LIVE=1 swift test --filter ClaudeLiveTests`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["REDCAR_LIVE"] == "1"), .serialized)
struct ClaudeLiveTests {
    private static let plannedFile = "redcar-live-test-note.txt"

    private func withLiveHost(_ body: (TestHost) async throws -> Void) async throws {
        let host = try TestHost(claude: .standard)
        defer { removeSessions(of: host) }
        try await withHost(host, body)
    }

    /// Claude Code keeps conversations in the home folder; these are of no use to anyone.
    private func removeSessions(of host: TestHost) {
        let projects = URL.homeDirectory.appending(path: ".claude/projects")
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where folder.contains(host.root.lastPathComponent) {
            try? FileManager.default.removeItem(at: projects.appending(path: folder))
        }
        let plans = URL.homeDirectory.appending(path: ".claude/plans")
        for file in (try? FileManager.default.contentsOfDirectory(atPath: plans.path)) ?? [] {
            let plan = plans.appending(path: file)
            if (try? String(contentsOf: plan, encoding: .utf8))?.contains(Self.plannedFile) == true { try? FileManager.default.removeItem(at: plan) }
        }
    }

    private func start(_ host: TestHost, _ prompt: String, mode: PermissionMode = .manual) async throws -> Agent.ID {
        let plan = AgentPlan(prompt: prompt, projectPath: host.project, model: "haiku", effort: .low, permissionMode: mode, usesWorktree: false)
        guard case .agent(let id) = try await host.client.perform(.startAgent(title: nil, plan)) else { throw HostError("No agent") }
        return id
    }

    private func wait(_ host: TestHost, _ id: Agent.ID, _ state: Agent.State, location: SourceLocation = #_sourceLocation) async throws {
        try await host.wait("\(state)", seconds: 90, location: location) { host.agent(id).state == state }
    }

    @Test func aQuestionAndAFollowUp() async throws {
        try await withLiveHost { host in
            let id = try await start(host, "Use AskUserQuestion to ask me exactly 'Which color?' with options Red and Blue. Then reply with only the color I chose, in capitals.")
            try await wait(host, id, .waiting)
            guard case .questions(let questions)? = host.agent(id).request?.kind, let question = questions.first else { Issue.record("Not a question: \(host.agent(id))"); return }
            #expect(question.options.map(\.label) == ["Red", "Blue"])
            try await host.reply(id, .answers([question.text: ["Blue"]]))
            try await wait(host, id, .finished)
            #expect(host.agent(id).outcome?.contains("BLUE") == true)
            #expect((host.agent(id).costUSD ?? 0) > 0 && host.agent(id).contextUsed != nil)
            try await host.say(id, "Which color did I choose? One word, lower case.")
            try await host.wait("the follow-up", seconds: 90) { host.agent(id).state == .finished && host.agent(id).outcome?.contains("blue") == true }
        }
    }

    @Test func permissionsAllowedDeniedAndAlwaysAllowed() async throws {
        try await withLiveHost { host in
            let id = try await start(host, "Run exactly this Bash command: mkdir alpha. If it is refused, do not try anything else; just say so.")
            try await wait(host, id, .waiting)
            guard case .permission(let permission)? = host.agent(id).request?.kind else { Issue.record("Not a permission: \(host.agent(id))"); return }
            #expect(permission.tool == "Bash" && permission.detail == "mkdir alpha")
            try await host.reply(id, .allow)
            try await wait(host, id, .finished)
            #expect(FileManager.default.fileExists(atPath: host.project + "/alpha"))

            try await host.say(id, "Run exactly this Bash command: mkdir beta. If it is refused, do not try anything else; just say so.")
            try await wait(host, id, .waiting)
            try await host.reply(id, .deny(reason: "No more folders, please."))
            try await host.wait("the end", seconds: 90) { host.agent(id).state != .working }
            #expect(!FileManager.default.fileExists(atPath: host.project + "/beta"))
            #expect(try await host.transcript(id).contains { if case .tool(let use) = $0.kind { use.status == .denied } else { false } })

            try await host.say(id, "I changed my mind. Run exactly this Bash command: touch gamma.txt")
            try await wait(host, id, .waiting)
            guard case .permission(let next)? = host.agent(id).request?.kind else { Issue.record("Not a permission: \(host.agent(id))"); return }
            #expect(next.alwaysRule?.hasPrefix("Bash(touch gamma.txt") == true)
            try await host.reply(id, .allowAlways)
            try await wait(host, id, .finished)
            // Only the rule: the session still asks about other things.
            #expect(host.agent(id).permissionMode == .manual)
        }
    }

    @Test func stoppingInTheMiddleAndGoingOn() async throws {
        try await withLiveHost { host in
            let id = try await start(host, "Write a 600 word story about a lighthouse. Plain prose, no tools.")
            try await host.wait("some text", seconds: 90) { host.agent(id).activity == "Writing a reply" }
            try await Task.sleep(for: .milliseconds(700))
            try await host.say(id, "And one about a bridge.")
            _ = try await host.client.perform(.setPermissionMode(id, .acceptEdits))
            #expect(host.agent(id).permissionMode == .acceptEdits)
            _ = try await host.client.perform(.interrupt(id))
            try await wait(host, id, .stopped)
            #expect(host.agent(id).activity == "Stopped by you")
            let items = try await host.transcript(id)
            #expect(items.contains { if case .assistant(let text) = $0.kind { text.count > 20 } else { false } })
            #expect(items.contains { $0.kind == .note("Not sent: And one about a bridge.") })
            try await host.say(id, "Never mind the story. What was it about? One word.")
            try await wait(host, id, .finished)
            #expect(host.agent(id).outcome?.lowercased().contains("lighthouse") == true)
        }
    }

    @Test func quittingAndComingBack() async throws {
        try await withLiveHost { first in
            let asks = try await start(first, "Use AskUserQuestion to ask me exactly 'Which fruit?' with options Apple and Plum. Then reply with only the fruit I chose, in capitals.")
            let remembers = try await start(first, "Remember the word 'tamarind'. Reply only: ok")
            try await wait(first, asks, .waiting)
            try await wait(first, remembers, .finished)
            // Long enough for Claude Code to have written its side down.
            try await Task.sleep(for: .seconds(2))
            await first.engine.shutdown()
            let second = try TestHost(claude: .standard, reusing: first)
            do {
                #expect(second.agent(asks).state == .waiting)
                try await second.reply(asks, .answers(["Which fruit?": ["Plum"]]))
                try await second.say(remembers, "Which word did I ask you to remember? One word.")
                try await wait(second, asks, .finished)
                try await wait(second, remembers, .finished)
                #expect(second.agent(asks).outcome?.contains("PLUM") == true)
                #expect(second.agent(remembers).outcome?.lowercased().contains("tamarind") == true)
                let cut = try await start(second, "Run the Bash command 'sleep 25' in the foreground, then reply only: done", mode: .auto)
                try await second.wait("the tool", seconds: 90) { second.agent(cut).state == .waiting || second.agent(cut).activity != "Starting Claude Code" && second.agent(cut).activity != "Thinking" }
            } catch {
                await second.engine.shutdown()
                throw error
            }
            await second.engine.shutdown()
        }
    }

    @Test func aPlanIsApproved() async throws {
        try await withLiveHost { host in
            let id = try await start(host, "Plan, in one line and without exploring or asking anything, to create \(Self.plannedFile) containing hi. Then call ExitPlanMode.", mode: .plan)
            try await wait(host, id, .waiting)
            guard case .plan(let plan)? = host.agent(id).request?.kind else { Issue.record("Not a plan: \(host.agent(id))"); return }
            #expect(plan.contains(Self.plannedFile))
            try await host.reply(id, .allow)
            try await host.wait("the permission or the end", seconds: 90) { host.agent(id).state != .working }
            #expect(host.agent(id).permissionMode != .plan)
        }
    }

    @Test func aFailedFirstTurnCanBeResumedWithAnotherModel() async throws {
        try await withLiveHost { host in
            let plan = AgentPlan(prompt: "Reply only: ok", projectPath: host.project, model: "no-such-model-1", permissionMode: .manual, usesWorktree: false)
            guard case .agent(let id) = try await host.client.perform(.startAgent(title: nil, plan)) else { return }
            try await wait(host, id, .failed)
            #expect(host.agent(id).outcome?.contains("no-such-model-1") == true)
            _ = try await host.client.perform(.stop(id))
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
            _ = try await host.client.perform(.setModel(id, "haiku"))
            _ = try await host.client.perform(.resume(id))
            try await wait(host, id, .finished)
            #expect(host.agent(id).outcome?.lowercased().contains("ok") == true)
        }
    }

    @Test func aStopBeforeTheFirstWordCanBeResumed() async throws {
        try await withLiveHost { host in
            let id = try await start(host, "The word is 'tamarind'. Reply only with that word.")
            try await host.wait("the session", seconds: 60) { host.agent(id).claudeSession != nil }
            _ = try await host.client.perform(.stop(id))
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
            #expect(host.agent(id).state == .stopped)
            try await host.say(id, "What is the word?")
            try await wait(host, id, .finished)
            #expect(host.agent(id).outcome?.lowercased().contains("tamarind") == true)
        }
    }

    @Test func aMissingConversation() async throws {
        try await withLiveHost { first in
            let id = try await start(first, "Reply only: ok")
            try await wait(first, id, .finished)
            await first.engine.shutdown()
            removeSessions(of: first)
            let second = try TestHost(claude: .standard, reusing: first)
            try await second.say(id, "Again")
            try? await wait(second, id, .failed)
            #expect(second.agent(id).outcome?.contains("no longer has this conversation") == true)
            await second.engine.shutdown()
        }
    }
}
#endif
