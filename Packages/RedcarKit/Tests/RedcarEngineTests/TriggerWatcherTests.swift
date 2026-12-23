#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@MainActor
@Suite struct TriggerWatcherTests {
    /// A watcher with a clock the test moves and a folder of its own.
    @MainActor
    final class Bench {
        let folder = URL.temporaryDirectory.appending(path: "redcar-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let jira = StubSource(), github = StubSource(), claude = StubClaude()
        var time: Date
        var calendar = losAngeles
        var script: String = ""
        var fired: [(trigger: String, event: TriggerEvent)] = []
        var statuses: [TriggerStatus] = []
        private(set) var watcher: TriggerWatcher!

        init(_ start: String = "2026-12-21 09:00") throws {
            time = try moment(start)
            relaunch()
        }

        isolated deinit { try? FileManager.default.removeItem(at: folder) }

        var storage: Storage { Storage(root: folder) }
        var ids: [String] { fired.map(\.event.id) }

        func relaunch(calendar: Calendar = losAngeles) {
            watcher = TriggerWatcher(
                storage: storage, claude: claude, jira: jira, github: github,
                scripts: ScriptSource(run: { [weak self] _ in .printed(await self?.script ?? "") }),
                calendar: calendar, now: { [weak self] in self?.time ?? .now }
            )
            watcher.onFire = { [weak self] in self?.fired.append(($0.name, $1)) }
            watcher.onStatus = { [weak self] in self?.statuses.append($0) }
        }

        /// Moves the clock and does whatever has become due.
        func pass(_ seconds: TimeInterval = 60) async {
            time += seconds
            await watcher.runDue()
        }

        func status(_ trigger: Trigger) -> TriggerStatus? { statuses.last { $0.id == trigger.id } }
    }

    private func jira(_ query: String = "q", isOn: Bool = true) -> Trigger {
        Trigger(name: "Tickets", isOn: isOn, when: .jira(query: query), then: .notify(text: "{{title}}"))
    }

    // MARK: Before it fires

    /// Whatever has to be found out first happens while nothing is recorded, so that quitting then costs nothing.
    @Test func quittingWhileGettingReadyLosesNothing() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", ["A-1"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.jira.set("q", ["A-1", "A-2"])
        var ready: [String] = []
        bench.watcher.willFire = { [bench] _, events in
            ready += events.map(\.id)
            bench.watcher.stop()
        }
        await bench.pass()
        #expect(ready == ["A-2"] && bench.fired.isEmpty)
        bench.relaunch()
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass()
        #expect(bench.ids == ["A-2"])
    }

    // MARK: Starts matching

    @Test func theFirstCheckOnlyRemembers() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", ["A-1", "A-2"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        #expect(bench.ids.isEmpty)
        #expect(bench.status(trigger)?.matchCount == 2)
        bench.jira.set("q", ["A-3", "A-1", "A-2"])
        await bench.pass()
        #expect(bench.ids == ["A-3"])
        #expect(bench.fired[0].event.fields["details"] == "About A-3")
        await bench.pass()
        #expect(bench.ids == ["A-3"])
    }

    @Test func leavingAndComingBackFiresAgain() async throws {
        let bench = try Bench()
        bench.jira.set("q", [])
        bench.watcher.adopt([jira()], everySeconds: 60)
        await bench.pass(0)
        for list in [["A-1"], [], ["A-1"]] { bench.jira.set("q", list); await bench.pass() }
        #expect(bench.ids == ["A-1", "A-1"])
    }

    @Test func severalNewItemsFireOldestFirst() async throws {
        let bench = try Bench()
        bench.jira.set("q", [])
        bench.watcher.adopt([jira()], everySeconds: 60)
        await bench.pass(0)
        bench.jira.set("q", ["A-9", "A-8", "A-7"])
        await bench.pass()
        #expect(bench.ids == ["A-7", "A-8", "A-9"])
    }

    @Test func aFailedCheckChangesNothing() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", ["A-1"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.jira.fail("q", .tooMany)
        await bench.pass()
        #expect(bench.status(trigger)?.problem == CheckFailure.tooMany.message)
        bench.jira.set("q", ["A-1", "A-2"])
        await bench.pass()
        #expect(bench.ids == ["A-2"])
        #expect(bench.status(trigger)?.problem == nil)
    }

    @Test func missingDetailsAreTriedAgain() async throws {
        let bench = try Bench()
        bench.jira.set("q", [])
        bench.watcher.adopt([jira()], everySeconds: 60)
        await bench.pass(0)
        bench.jira.set("q", ["A-1"])
        bench.jira.failDetails(CheckFailure("Down"))
        await bench.pass()
        #expect(bench.ids.isEmpty)
        bench.jira.failDetails(nil)
        await bench.pass()
        #expect(bench.ids == ["A-1"])
    }

    @Test func quittingNeitherRepeatsNorForgets() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", ["A-1"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.relaunch()
        bench.jira.set("q", ["A-1", "A-2"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass()
        #expect(bench.ids == ["A-2"])
    }

    @Test func itIsRecordedBeforeItFires() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", [])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        var seen: Set<String>?
        bench.watcher.onFire = { fired, _ in seen = bench.storage.load(TriggerMemory.self, "triggers/\(fired.id.uuidString).json")?.seen }
        bench.jira.set("q", ["A-1"])
        await bench.pass()
        #expect(seen == ["A-1"])
    }

    @Test func nothingFiresIfItCantBeRecorded() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", [])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        let triggers = bench.folder.appending(path: "triggers")
        try FileManager.default.removeItem(at: triggers)
        try Data().write(to: triggers)
        bench.jira.set("q", ["A-1"])
        await bench.pass()
        #expect(bench.ids.isEmpty)
        #expect(bench.status(trigger)?.problem?.contains("couldn’t write") == true)
        try FileManager.default.removeItem(at: triggers)
        await bench.pass()
        #expect(bench.ids == ["A-1"])
    }

    @Test func aNewQueryStartsOver() async throws {
        let bench = try Bench()
        var trigger = jira()
        bench.jira.set("q", ["A-1"])
        bench.jira.set("other", ["B-1", "B-2"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        trigger.when = .jira(query: "other")
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        #expect(bench.ids.isEmpty)
        // A new name or action is not a new query.
        trigger.name = "Renamed"
        bench.watcher.adopt([trigger], everySeconds: 60)
        bench.jira.set("other", ["B-1", "B-2", "B-3"])
        await bench.pass()
        #expect(bench.ids == ["B-3"])
        #expect(bench.fired[0].trigger == "Renamed")
    }

    @Test func turningOnStartsOver() async throws {
        let bench = try Bench()
        var trigger = jira()
        bench.jira.set("q", ["A-1"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        trigger.isOn = false
        bench.watcher.adopt([trigger], everySeconds: 60)
        bench.jira.set("q", ["A-1", "A-2"])
        await bench.pass()
        #expect(bench.jira.checks.count == 1)
        trigger.isOn = true
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        await bench.pass()
        #expect(bench.ids.isEmpty)
        #expect(bench.jira.checks.count == 3)
    }

    @Test func deletingForgets() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", ["A-1"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        let file = bench.folder.appending(path: "triggers/\(trigger.id.uuidString).json").path
        #expect(FileManager.default.fileExists(atPath: file))
        bench.watcher.adopt([], everySeconds: 60)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    /// `gh auth switch` makes "asked for my review" someone else's list.
    @Test func anotherAccountStartsOver() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", ["work-1", "work-2"], account: "work")
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.jira.set("q", ["home-1", "home-2"], account: "home")
        await bench.pass()
        #expect(bench.ids.isEmpty && bench.status(trigger)?.matchCount == 2)
        bench.jira.set("q", ["home-1", "home-2", "home-3"], account: "home")
        await bench.pass()
        #expect(bench.ids == ["home-3"])
        bench.relaunch()
        bench.jira.set("q", ["work-1", "work-2"], account: "work")
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass()
        #expect(bench.ids == ["home-3"])
    }

    @Test func aNewNameForARepositoryIsNotNewWork() async throws {
        let bench = try Bench(), trigger = jira()
        func items(_ repo: String, _ numbers: [Int], id: Bool = true) -> [FoundItem] {
            numbers.map { FoundItem(id: "https://github.com/\(repo)/pull/\($0)", title: "t", summary: "", remoteID: id ? "PR_\($0)" : "") }
        }
        // As versions that knew only addresses remembered it.
        bench.jira.set("q", items: items("acme/web", [1, 2], id: false))
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.jira.set("q", items: items("acme/web", [1, 2]))
        await bench.pass()
        bench.jira.set("q", items: items("acme/storefront", [3, 1, 2]))
        await bench.pass()
        #expect(bench.ids == ["https://github.com/acme/storefront/pull/3"])
    }

    // MARK: Pace

    @Test func aClockSetBackDoesNotStopTheChecks() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.set("q", [])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.jira.set("q", ["A-1"])
        await bench.pass(-6 * 3600)
        #expect(bench.ids == ["A-1"])
        // Only a little back, or not at all: the usual wait.
        await bench.pass(-10)
        await bench.pass(5)
        #expect(bench.jira.checks.count == 3)
    }

    @Test func failuresAreTriedLessAndLessOften() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.fail("q", CheckFailure("Down"))
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        var waits: [TimeInterval] = []
        for _ in 0..<6 {
            let next = try #require(bench.status(trigger)?.nextCheck)
            waits.append(next.timeIntervalSince(bench.time))
            await bench.pass(waits.last! - 1)
            await bench.pass(1)
        }
        #expect(waits == [60, 120, 240, 480, 900, 900])
        #expect(bench.jira.checks.count == 7)
        // Signing in calls `watch` again, which shouldn't have to wait.
        bench.jira.set("q", [])
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        #expect(bench.status(trigger)?.problem == nil)
    }

    @Test func waitsAsLongAsTheServiceSays() async throws {
        let bench = try Bench(), trigger = jira()
        bench.jira.fail("q", CheckFailure("Slow down", retryAfter: 700))
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        #expect(bench.status(trigger)?.nextCheck == bench.time + 700)
    }

    @Test func gitHubTriggersShareOneRequest() async throws {
        let bench = try Bench()
        let first = Trigger(name: "1", isOn: true, when: .github(query: "a"), then: .notify(text: ""))
        let second = Trigger(name: "2", isOn: true, when: .github(query: "b"), then: .notify(text: ""))
        bench.github.set("a", [])
        bench.github.set("b", [])
        bench.watcher.adopt([first], everySeconds: 60)
        await bench.pass(0)
        await bench.pass(40)
        bench.watcher.adopt([first, second], everySeconds: 60)
        await bench.pass(0)
        await bench.pass(60)
        #expect(bench.github.checks == [["a"], ["a", "b"], ["a", "b"]])
    }

    @Test func statusesAreNotSentForEveryLook() async throws {
        let bench = try Bench()
        let trigger = Trigger(name: "s", isOn: true, when: .command(script: "x", everySeconds: 10), then: .notify(text: ""))
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        let before = bench.statuses.count
        for _ in 0..<6 { await bench.pass(10) }
        #expect((1...2).contains(bench.statuses.count - before))
    }

    @Test func anEditDuringACheckWins() async throws {
        let bench = try Bench(), trigger = jira()
        var edited = trigger
        edited.when = .jira(query: "other")
        bench.jira.set("q", [])
        bench.jira.set("other", ["B-1"])
        bench.watcher.adopt([trigger], everySeconds: 60)
        bench.jira.duringNextCheck { [edited] in bench.watcher.adopt([edited], everySeconds: 60) }
        await bench.pass(0)
        #expect(bench.status(trigger)?.lastChecked == nil)
        await bench.pass()
        await bench.pass()
        #expect(bench.jira.checks == [["q"], ["other"], ["other"]])
        #expect(bench.ids.isEmpty)
    }

    @Test func theLoopChecksOnItsOwn() async throws {
        let bench = try Bench()
        bench.jira.set("q", ["A-1"])
        bench.watcher.watch([jira()], everySeconds: 60)
        for _ in 0..<200 where bench.status(jira()) == nil && bench.jira.checks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!bench.jira.checks.isEmpty)
        bench.watcher.stop()
    }

    // MARK: Scripts

    @Test func scriptsFireForNewLines() async throws {
        let bench = try Bench()
        bench.script = #"{"id":1,"title":"One"}"#
        let trigger = Trigger(name: "s", isOn: true, when: .command(script: "x", everySeconds: 60), then: .notify(text: ""))
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(0)
        bench.script += "\n" + #"{"id":2,"title":"Two","url":"https://example.com","details":"More"}"#
        await bench.pass()
        #expect(bench.fired.map(\.event.title) == ["Two"])
        #expect(bench.fired.first?.event.fields["details"] == "More")
        bench.script = "oops"
        await bench.pass()
        #expect(bench.status(trigger)?.problem?.contains("Line 1") == true)
    }

    // MARK: Schedules

    private func daily(_ hour: Int, _ minute: Int, _ days: Set<Int> = Trigger.Schedule.workdays, _ action: Trigger.Action = .notify(text: "Now")) -> Trigger {
        Trigger(name: "Daily", isOn: true, when: .schedule(.init(hour: hour, minute: minute, weekdays: days)), then: action)
    }

    @Test func runsOnceAtItsTimeOnItsDays() async throws {
        let bench = try Bench("2026-12-18 08:00") // a Friday
        let trigger = daily(8, 30)
        bench.watcher.adopt([trigger], everySeconds: 60)
        #expect(bench.status(trigger)?.nextCheck == (try moment("2026-12-18 08:30")))
        await bench.pass(29 * 60)
        #expect(bench.ids.isEmpty)
        for _ in 0..<5 { await bench.pass(60) }
        #expect(bench.ids == ["2026-12-18"])
        #expect(bench.status(trigger)?.nextCheck == (try moment("2026-12-21 08:30")))
        for _ in 0..<(3 * 24) { await bench.pass(3600) }
        #expect(bench.ids == ["2026-12-18", "2026-12-21"])
    }

    @Test(arguments: [("2026-12-22 11:59", true, 1), ("2026-12-22 12:00", true, 0), ("2026-12-22 10:29", false, 1), ("2026-12-22 10:30", false, 0)])
    func missedTimesAreCaughtUpWhileStillUseful(wake: String, isSummary: Bool, runs: Int) async throws {
        let bench = try Bench("2026-12-21 20:00")
        let trigger = daily(8, 30, Trigger.Schedule.workdays, isSummary ? .morningSummary : .notify(text: "Now"))
        bench.watcher.adopt([trigger], everySeconds: 60)
        bench.relaunch()
        bench.time = try moment(wake)
        bench.watcher.adopt([trigger], everySeconds: 60)
        for _ in 0..<3 { await bench.pass(0) }
        #expect(bench.ids.count == runs)
    }

    @Test func turningOnAfterTheTimeWaitsForTomorrow() async throws {
        let bench = try Bench("2026-12-21 09:00")
        let trigger = daily(8, 30, Trigger.Schedule.workdays, .morningSummary)
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(60)
        #expect(bench.ids.isEmpty)
        #expect(bench.status(trigger)?.nextCheck == (try moment("2026-12-22 08:30")))
    }

    @Test func movingTheTimeDoesNotRunItTwiceInADay() async throws {
        let bench = try Bench("2026-12-21 08:29")
        var trigger = daily(8, 30)
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(120)
        trigger.when = .schedule(.init(hour: 9, minute: 0))
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(3600)
        #expect(bench.ids == ["2026-12-21"])
        await bench.pass(24 * 3600)
        #expect(bench.ids == ["2026-12-21", "2026-12-22"])
    }

    @Test func survivesClockChanges() async throws {
        let everyDay = Set(1...7)
        // 2:30 doesn't exist on March 8; 1:30 comes twice on November 1.
        for (start, hour, day, expected) in [("2026-03-07 12:00", 2, "2026-03-08", "2026-03-08T10:00:00Z"), ("2026-10-31 12:00", 1, "2026-11-01", "2026-11-01T08:30:00Z")] {
            let bench = try Bench(start)
            let trigger = daily(hour, 30, everyDay)
            bench.watcher.adopt([trigger], everySeconds: 60)
            #expect(bench.status(trigger)?.nextCheck?.formatted(.iso8601) == expected)
            for _ in 0..<(24 * 6) { await bench.pass(600) }
            #expect(bench.ids == [day])
        }
    }

    @Test func lateEveningIsCaughtUpAfterMidnight() async throws {
        let bench = try Bench("2026-12-21 20:00")
        let trigger = daily(23, 30, Set(1...7))
        bench.watcher.adopt([trigger], everySeconds: 60)
        bench.time = try moment("2026-12-22 00:45")
        await bench.pass(0)
        #expect(bench.ids == ["2026-12-21"])
        bench.time = try moment("2026-12-22 23:31")
        await bench.pass(0)
        #expect(bench.ids == ["2026-12-21", "2026-12-22"])
    }

    @Test func flyingWestDoesNotRepeatTheDay() async throws {
        var newYork = losAngeles
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let bench = try Bench("2026-12-21 05:00")
        bench.relaunch(calendar: newYork)
        let trigger = daily(8, 30)
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(45 * 60) // 8:45 in New York
        #expect(bench.ids == ["2026-12-21"])
        bench.relaunch()
        bench.watcher.adopt([trigger], everySeconds: 60)
        await bench.pass(3 * 3600) // 8:45 in Los Angeles
        #expect(bench.ids == ["2026-12-21"])
    }

    // MARK: Standing answers

    /// The person may have been quicker, so only the engine knows whether it was used.
    @Test func matchingAloneIsNotFiring() async throws {
        let bench = try Bench()
        let trigger = Trigger(name: "a", isOn: true, when: asking(example: "What next?"), then: .reply(text: "Post it"))
        bench.watcher.adopt([trigger], everySeconds: 60)
        let agent = Agent(title: "x", reason: .person(device: nil), state: .waiting, activity: "", projectPath: "/p")
        #expect(await bench.watcher.match(.asks, text: "What next?", agent: agent, among: [trigger]) == trigger)
        #expect(bench.statuses.allSatisfy { $0.lastFired == nil })
    }

    // MARK: Preview

    @Test func previewShowsWhatMatchesWithoutChangingAnything() async throws {
        let bench = try Bench(), trigger = jira(isOn: false)
        bench.jira.set("q", ["A-1", "A-2"])
        #expect(await bench.watcher.preview(trigger).matches.map(\.id) == ["A-1", "A-2"])
        bench.jira.fail("q", CheckFailure("No such field"))
        #expect(await bench.watcher.preview(trigger).problem == "No such field")
        #expect(await bench.watcher.preview(daily(8, 30)).nextRun == (try moment("2026-12-22 08:30")))
        #expect(bench.ids.isEmpty && bench.statuses.isEmpty)
    }

    @Test func previewNeverRunsAScriptNobodyTurnedOn() async throws {
        let bench = try Bench()
        bench.script = #"{"id":1}"#
        var trigger = Trigger(name: "s", when: .command(script: "x", everySeconds: 60), then: .notify(text: ""))
        #expect(await bench.watcher.preview(trigger).matches.isEmpty)
        trigger.isOn = true
        #expect(await bench.watcher.preview(trigger).problem != nil)
        bench.watcher.adopt([trigger], everySeconds: 60)
        #expect(await bench.watcher.preview(trigger).matches.map(\.id) == ["1"])
        bench.script = #"{"id":1,"repo":"acme/tools"}"#
        #expect(await bench.watcher.preview(trigger).matches.map(\.place) == [.repository("acme/tools")])
        trigger.when = .command(script: "y", everySeconds: 60)
        #expect(await bench.watcher.preview(trigger).matches.isEmpty)
    }
}
#endif
