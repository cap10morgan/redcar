#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

/// Turns that overlap: questions left open, stops, limits, check-backs and quitting.
@MainActor
@Suite struct AgentTurnTests {
    private func asked(_ host: TestHost) -> Int { host.engine.state.recent.count { $0.kind == .asked } }

    // MARK: A question nobody has answered

    @Test(arguments: ["quietly", "fails", "dies"])
    func aQuestionStaysOpenWhileClaudeGoesOnByItself(_ then: String) async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("aside \(then) The tests are running. Which database should I use?")
            try await host.wait(id, .waiting)
            let request = try #require(host.agent(id).request)
            var changed = false, news = 0
            for _ in 0..<2000 where news < 3 || (try? host.session(id).turnNumber) != 2 {
                changed = changed || host.agent(id).request != request || host.agent(id).state != .waiting
                news = try await host.transcript(id).count
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(news == 3)
            // The end of that turn comes just after its words.
            try await Task.sleep(for: .milliseconds(300))
            #expect(!changed && host.agent(id).request == request && host.agent(id).state == .waiting)
            #expect(asked(host) == 1)
            #expect(!host.engine.state.recent.contains { $0.kind == .finished })

            try await host.reply(id, .text("say Postgres"))
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "Postgres")
        }
    }

    @Test func aQuestionCanBeAnsweredWhileClaudeIsBusyWithSomethingElse() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("aside works Which database should I use?")
            try await host.wait(id, .waiting)
            try await host.wait("the other work") { (try? host.session(id).turnNumber) == 2 }
            try await host.reply(id, .text("say Postgres"))
            #expect(host.agent(id).state == .working && host.agent(id).queuedMessages == ["say Postgres"])
            _ = try await host.client.perform(.interrupt(id))
            try await host.wait(id, .stopped)
            #expect(host.agent(id).request == nil)
        }
    }

    @Test func aPermissionInBetweenGivesWayToTheQuestion() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("aside permits Which database should I use?")
            try await host.wait("the permission") { if case .permission? = host.agent(id).request?.kind { true } else { false } }
            try await host.reply(id, .allow)
            try await host.wait("the question") { if case .message? = host.agent(id).request?.kind { true } else { false } }
            #expect(host.agent(id).state == .waiting && host.agent(id).activity == "Which database should I use?")
            // The question was asked once and so was the permission.
            #expect(asked(host) == 2)
        }
    }

    @Test func aNewerQuestionReplacesIt() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("aside asks Which database should I use?")
            try await host.wait("the newer one") { host.agent(id).request?.summary == "Never mind. Shall I go on?" }
            try await host.reply(id, .text("say Yes"))
            try await host.wait(id, .finished)
        }
    }

    @Test(arguments: ["permit ls", "plan Do it"])
    func aMessageForLaterLeavesTheRequestOpen(_ prompt: String) async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start(prompt)
            try await host.wait(id, .waiting)
            let request = try #require(host.agent(id).request)
            try await host.say(id, "say By the way")
            #expect(host.agent(id).state == .waiting && host.agent(id).request == request)
            #expect(host.agent(id).queuedMessages == ["say By the way"])
            try await host.reply(id, .allow)
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "By the way" && host.decisions.count == 1)
        }
    }

    @Test(arguments: ["permit ls", "plan Do it", "ask Which color?"])
    func alsoWhenRedcarWasRestarted(_ prompt: String) async throws {
        let before = try TestHost()
        let id = try await before.start(prompt)
        try await before.wait(id, .waiting)
        try await withHost(before.restarted()) { host in
            let request = try #require(host.agent(id).request)
            try await host.say(id, "say By the way")
            #expect(host.agent(id).state == .waiting && host.agent(id).request == request)
            #expect(host.agent(id).queuedMessages == ["say By the way"] && host.launches.count == 1)
            try await host.reply(id, prompt.hasPrefix("ask") ? .answers(["Which color?": ["Blue"]]) : .allow)
            try await host.wait("the end") { host.agent(id).outcome == "By the way" }
            // First the answer, then what was written for later.
            #expect(host.said.count >= 2 && host.said.last == "say By the way" && host.said.dropLast().last?.hasPrefix("You ") == true)
        }
    }

    /// The message answers the question. The permission still needs its yes.
    @Test func alsoWhenAQuestionIsOpenBesidesThePermission() async throws {
        let before = try TestHost()
        let id = try await before.start("aside permits Which database should I use?")
        try await before.wait("the permission") { if case .permission? = before.agent(id).request?.kind { true } else { false } }
        try await withHost(before.restarted()) { host in
            let request = try #require(host.agent(id).request)
            try await host.say(id, "say Postgres")
            #expect(host.agent(id).state == .waiting && host.agent(id).request == request && host.agent(id).queuedMessages == ["say Postgres"])
            try await host.reply(id, .allow)
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "Postgres")
        }
    }

    @Test func anAnswerTakenBackLeavesTheQuestionOpen() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("aside works Which database should I use?")
            try await host.wait(id, .waiting)
            try await host.wait("the other work") { (try? host.session(id).turnNumber) == 2 }
            let request = try #require(host.agent(id).request)
            try await host.reply(id, .text("say Postgres"))
            try await host.say(id, "say Or MySQL")
            _ = try await host.client.perform(.unqueueMessage(id, "say Postgres"))
            // Something is still said to it.
            #expect(host.agent(id).state == .working)
            _ = try await host.client.perform(.unqueueMessage(id, "say Or MySQL"))
            #expect(host.agent(id).state == .waiting && host.agent(id).request?.id == request.id)
            try await host.reply(id, .text("say SQLite"))
            #expect(host.agent(id).state == .working && host.agent(id).queuedMessages == ["say SQLite"])
        }
    }

    // MARK: Whose turn it is to answer

    @Test func aTriggerDoesNotAnswerWhatCameOfItsOwnAnswer() async throws {
        try await withHost(TestHost()) { host in
            try await host.add(Trigger(name: "Post them", isOn: true, when: asking("what next"), then: .reply(text: "aside permits Posted. What should I do next?")))
            let id = try await host.start("say What should I do next?")
            try await host.wait("the permission") { if case .permission? = host.agent(id).request?.kind { true } else { false } }
            // A yes says nothing new.
            try await host.reply(id, .allow)
            try await host.wait("the question") { host.agent(id).request?.summary == "Posted. What should I do next?" }
            #expect(host.said.count == 2)
            #expect(try host.session(id).work.repliers?.count == 1)

            try await host.say(id, "say And now what should I do?")
            try await host.wait("the reply to that") { host.said.count == 4 }
        }
    }

    @Test func aTriggerRepliesOnceWhenAnAgentFinishes() async throws {
        try await withHost(TestHost()) { host in
            try await host.add(Trigger(name: "Test it", isOn: true, when: .agent(.init(moment: .finishes)), then: .reply(text: "say The tests pass")))
            let id = try await host.start("say Done")
            try await host.wait("the reply") { host.said.contains("say The tests pass") && host.agent(id).state == .finished }
            try await Task.sleep(for: .milliseconds(300))
            #expect(host.said.count { $0 == "say The tests pass" } == 1)
        }
    }

    @Test func recentSaysAnAgentWaitsOnlyWhenItReallyDoes() async throws {
        try await withHost(TestHost()) { host in
            host.watcher.delay = .milliseconds(100)
            try await host.add(Trigger(name: "Always blue", isOn: true, when: asking("colours"), then: .reply(text: "Blue")))
            let covered = try await host.start("ask Which color?")
            try await host.wait(covered, .finished)
            #expect(asked(host) == 0)

            host.watcher.answers = false
            let open = try await host.start("ask Which color?")
            try await host.wait(open, .waiting)
            #expect(host.agent(open).request?.isBeingChecked == true)
            #expect(asked(host) == 0)
            try await host.wait("the check") { host.agent(open).request?.isBeingChecked == false }
            #expect(asked(host) == 1)
        }
    }

    // MARK: Stopping

    @Test(arguments: ["say Hello again", "ask Which color?"])
    func whatIsSaidAfterStopIsNotStopped(_ message: String) async throws {
        try await withHost(TestHost(stopPatience: .seconds(1))) { host in
            let id = try await host.start("linger")
            try await host.wait("the tool") { host.agent(id).activity == "Running the tests" }
            try await host.say(id, "say Dropped")
            _ = try await host.client.perform(.interrupt(id))
            try await host.say(id, message)
            try await host.wait("the new turn") { [.finished, .waiting].contains(host.agent(id).state) }
            // Longer than Stop would have waited.
            try await Task.sleep(for: .seconds(1.2))
            #expect([.finished, .waiting].contains(host.agent(id).state))
            #expect(host.launches.count == 1)
            let notes = try await host.transcript(id).compactMap { if case .note(let text) = $0.kind { text } else { nil } }
            #expect(notes == ["Not sent: say Dropped", "Stopped by you"])
        }
    }

    /// Whether Claude has to be ended because it doesn't listen, or because only its subagents are at work.
    @Test(arguments: ["deaf", "delegate"])
    func whatIsSaidAfterStopIsSentToANewProcess(_ prompt: String) async throws {
        try await withHost(TestHost(stopPatience: .milliseconds(300))) { host in
            let id = try await host.start(prompt)
            try await host.wait("the work") { host.agent(id).activity == (prompt == "deaf" ? "Waiting a long time" : "Waiting for a subagent: Take for ever") }
            _ = try await host.client.perform(.interrupt(id))
            try await host.say(id, "say Do this instead")
            try await host.wait(id, .finished)
            #expect(host.agent(id).outcome == "Do this instead" && host.launches.count == 2)
            #expect(try await host.transcript(id).contains { $0.kind == .note("Stopped by you") })
        }
    }

    @Test func stopTakesBackAYesGivenAfterARestart() async throws {
        let before = try TestHost()
        let id = try await before.start("permit again")
        try await before.wait(id, .waiting)
        try await withHost(before.restarted()) { host in
            try await host.reply(id, .allow)
            _ = try await host.client.perform(.stop(id))
            #expect(host.agent(id).state == .stopped)
            try await host.say(id, "permit again")
            try await host.wait(id, .waiting)
            #expect(host.decisions.isEmpty)
        }
    }

    @Test func stopHoldsForAnAgentQueuedAgainAfterALimit() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TestClock(now)
        try await withHost(TestHost(now: { clock.now })) { host in
            var settings = host.engine.state.settings
            settings.maxWorkingAgents = 1
            settings.resumesAfterLimit = true
            _ = try await host.client.perform(.saveSettings(settings))
            let limited = try await host.start("limit 1800003600")
            try await host.wait(limited, .stopped)
            #expect(host.agent(limited).limitedUntil != nil)
            let busy = try await host.start("slow")
            clock.now = now.addingTimeInterval(4000)
            host.engine.resumeAfterLimits()
            #expect(host.agent(limited).state == .queued && host.agent(limited).limitedUntil == nil)
            _ = try await host.client.perform(.stop(limited))
            host.engine.resumeAfterLimits()
            #expect(host.agent(limited).state == .stopped)
            _ = try await host.client.perform(.stop(busy))
        }
    }

    // MARK: Check-backs

    @Test func aProcessWithSomethingScheduledIsKept() async throws {
        try await withHost(TestHost(idleLimit: .milliseconds(50))) { host in
            let id = try await host.start(#"schedule {"tool":"CronCreate","cron":"0 3 * * *","prompt":"x","recurring":true,"says":"Scheduled recurring job 7d9d51e6 (Every day)."}"#)
            try await host.wait(id, .finished)
            try await Task.sleep(for: .milliseconds(400))
            #expect(try host.session(id).isLive)
            try await host.say(id, #"schedule {"tool":"CronDelete","id":"7d9d51e6","says":"Cancelled job 7d9d51e6."}"#)
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
        }
    }

    @Test(arguments: [true, false])
    func stopEndsWhatIsScheduled(whileWorking: Bool) async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start(#"schedule {"tool":"CronCreate","cron":"*/5 * * * *","prompt":"x","recurring":true,"says":"Scheduled recurring job 7d9d51e6 (Every 5 minutes)."}"#)
            try await host.wait(id, .finished)
            #expect(host.agent(id).isScheduled == true)
            if whileWorking {
                try await host.say(id, "slow")
                try await host.wait("the tool") { host.agent(id).activity == "Running the tests" }
                _ = try await host.client.perform(.interrupt(id))
                try await host.wait(id, .stopped)
            } else {
                _ = try await host.client.perform(.stop(id))
                #expect(host.agent(id).state == .finished)
                #expect(try await host.transcript(id).last?.kind == .note("Stopped by you. It won’t come back to this by itself."))
            }
            try await host.wait("the process to end") { (try? host.session(id).isLive) == false }
            #expect(host.agent(id).isScheduled == nil)
        }
    }

    @Test func aCheckBackThatCameIsOver() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("wakeup")
            try await host.wait("the check-back") { host.agent(id).outcome == "All of it is done" && host.agent(id).state == .finished }
            #expect(host.agent(id).isScheduled == nil)
            // A command that is done wakes Claude too, and the check-back is still to come.
            let other = try await host.start("wakeup task")
            try await host.wait("the news") { host.agent(other).outcome == "All of it is done" && host.agent(other).state == .finished }
            #expect(host.agent(other).isScheduled == true)
        }
    }

    @Test func onlyWhatIsDueCanHaveCome() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var checkBacks = CheckBacks()
        checkBacks.began(.init(id: "a", name: "ScheduleWakeup", input: ["delaySeconds": .int(1200)]))
        checkBacks.ended(.init(toolUseID: "a", text: "Next wakeup scheduled", isError: false, wasDenied: false), now: now)
        checkBacks.claudeCameBack(now: now.addingTimeInterval(600))
        #expect(checkBacks.last != nil)
        checkBacks.claudeCameBack(now: now.addingTimeInterval(1200))
        #expect(checkBacks.last == nil)
        checkBacks.began(.init(id: "b", name: "CronCreate", input: ["cron": "*/5 * * * *"]))
        checkBacks.ended(.init(toolUseID: "b", text: "Scheduled recurring job 7d9d51e6 (…).", isError: false, wasDenied: false), now: now)
        checkBacks.claudeCameBack(now: now.addingTimeInterval(9000))
        #expect(checkBacks.last == .distantFuture, "it comes again")
    }

    @Test func checkBacksAreOverWhenTheirTimeHasPassed() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 50, second: 30)))
        func last(_ name: String, _ input: JSONValue, _ says: String, isError: Bool = false) -> Date? {
            var checkBacks = CheckBacks()
            checkBacks.began(.init(id: "t", name: name, input: input))
            checkBacks.ended(.init(toolUseID: "t", text: says, isError: isError, wasDenied: false), now: now, calendar: calendar)
            return checkBacks.last
        }
        let once: JSONValue = ["cron": "10 0 1 1 *", "recurring": false]
        #expect(last("CronCreate", once, "Scheduled one-shot task c7ed1c95 (10 0 1 1 *).") == now.addingTimeInterval(20 * 60 - 30 + 45 * 60))
        #expect(last("CronCreate", ["cron": "*/5 * * * *"], "Scheduled recurring job 7d9d51e6 (…).") == .distantFuture)
        #expect(last("ScheduleWakeup", ["delaySeconds": .int(1200)], "Next wakeup scheduled") == now.addingTimeInterval(1200 + 45 * 60))
        #expect(last("CronCreate", once, "No", isError: true) == nil)
        #expect(last("Bash", ["command": "ls"], "x") == nil)
    }

    // MARK: Quitting

    /// If Redcar crashes, a Claude in the middle of its turn goes on by itself. One that still has its Redcar is left alone.
    @Test(arguments: [true, false]) func whatACrashLeftRunningIsEndedBeforeAnotherStarts(isOrphan: Bool) async throws {
        let before = try TestHost()
        let id = try await before.start("slow")
        try await before.wait("the tool") { before.agent(id).activity == "Running the tests" }
        before.engine.disk.flush()
        let storage = before.engine.disk.storage, path = SavedAgent.path(id)
        #expect(try #require(storage.load(SavedAgent.self, path)).work.process?.pid == before.processIDs.last)
        await before.engine.shutdown()
        var saved = try #require(storage.load(SavedAgent.self, path))
        #expect(saved.work.process == nil)

        // Takes its time to end, and has started something itself. The shell around it is gone at once.
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(filePath: "/bin/sh")
        let work = "trap 'sleep 0.5; exit 0' TERM; sleep 100 & echo $$ $!; while :; do sleep 0.05; done"
        shell.arguments = ["-c", isOrphan ? "(exec /bin/sh -c \"$0\") &" : "exec /bin/sh -c \"$0\"", work]
        shell.standardOutput = output
        try shell.run()
        let left = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }.compactMap(KnownProcess.init)
        try #require(left.count == 2)
        defer { left.forEach { $0.kill() } }
        try await before.wait("the shell") { left[0].isOrphan == isOrphan }
        saved.work.process = left[0]
        saved.agent.state = .working
        try storage.save(saved, path)
        try await withHost(TestHost(reusing: before)) { host in
            #expect(host.agent(id).state == .stopped)
            _ = try await host.client.perform(.resume(id))
            try await host.wait("the new one") { host.launches.count == 2 }
            #expect(left.map(\.isRunning) == (isOrphan ? [false, false] : [true, true]))
            _ = try await host.client.perform(.stop(id))
        }
    }

    @Test func aLaterProcessWithTheSameNumberIsLeftAlone() async throws {
        let other = Process()
        other.executableURL = URL(filePath: "/bin/sleep")
        other.arguments = ["100"]
        try other.run()
        var known = try #require(KnownProcess(other.processIdentifier))
        known.started -= 1
        await known.end(insistAfter: .zero)
        #expect(other.isRunning)
        known.started += 1
        await known.end(insistAfter: .zero)
        #expect(!known.isRunning)
    }

    @Test func quittingRemembersAWorktreeThatIsStillBeingMade() async throws {
        let before = try TestHost()
        before.git.set { $0.delay = .milliseconds(300) }
        let id = try await before.start("say Hello", worktree: true)
        try await before.wait("git to begin") { before.git.behaviour.asked == 1 }
        try await withHost(before.restarted()) { host in
            #expect(host.agent(id).branch == "redcar/say-hello")
            _ = try await host.client.perform(.resume(id))
            try await host.wait(id, .finished)
            #expect(host.git.behaviour.made.isEmpty)
        }
    }

    @Test func nothingClaudeStartedIsLeftWhenQuittingIsDone() async throws {
        let host = try TestHost()
        try await host.start("detach")
        try await host.wait("the child") { host.log.contains { $0["child"] != nil } }
        let children = host.log.compactMap { $0["child"]?.integer }
        let child = try pid_t(#require(children.first))
        try await host.wait("the tool") { host.engine.state.agents.first?.activity == "Running the tests" }
        await host.engine.shutdown()
        // Killed is not yet reaped, but it no longer runs.
        for _ in 0..<10 where kill(child, 0) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(kill(child, 0) != 0)
        kill(child, SIGKILL)
        await host.close()
    }

    @Test func aSignedOutClaudeSaysWhereToSignIn() async throws {
        try await withHost(TestHost()) { host in
            let id = try await host.start("error Not logged in · Please run /login")
            try await host.wait(id, .failed)
            #expect(host.agent(id).outcome == "Claude Code isn’t signed in. Run “claude” in Terminal and sign in, then press Resume.")
        }
    }
}

/// A time the test sets.
final class TestClock: Sendable {
    private let state: Mutex<Date>
    init(_ now: Date) { state = Mutex(now) }
    var now: Date {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}
#endif
