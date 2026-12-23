#if os(macOS)
import Foundation
import RedcarModel

/// What a trigger has already seen, kept on disk so that quitting neither repeats nor forgets.
struct TriggerMemory: Codable, Equatable {
    /// What it watches. When that changes, everything below it is about something else.
    var subject: Trigger.Condition?
    /// The items at the last complete check. Nil until there has been one.
    var seen: Set<String>?
    /// Whose list that was.
    var account: String?
    var matchCount: Int?
    /// When a schedule was turned on.
    var since: Date?
    /// The day a schedule last ran, such as "2026-12-22".
    var lastRunDay: String?
    var lastFired: Date?

    mutating func forget() {
        subject = nil
        seen = nil
        account = nil
        matchCount = nil
        since = nil
    }
}

@MainActor
public final class TriggerWatcher: TriggerWatching {
    public var onFire: ((Trigger, TriggerEvent) -> Void)?
    public var onStatus: ((TriggerStatus) -> Void)?
    public var willFire: ((Trigger, [TriggerEvent]) async -> Void)?

    private struct Watched {
        var trigger: Trigger
        var memory: TriggerMemory
        var lastChecked: Date?
        var nextCheck: Date?
        /// How far ahead `nextCheck` was set. If it is further away than that, the clock was set back.
        var wait: TimeInterval = 0
        var problem: String?
        var failures = 0

        func isDue(at date: Date) -> Bool {
            guard let nextCheck else { return true }
            return nextCheck <= date || nextCheck.timeIntervalSince(date) > wait
        }
        /// The check under way. An answer that comes back for another one is out of date.
        var check: UUID?
        var sent: (status: TriggerStatus, at: Date)?
    }

    private let storage: Storage
    private let jira: any ItemSource
    private let github: any ItemSource
    private let scripts: ScriptSource
    private let judge: StandingAnswerJudge
    private let calendar: Calendar
    private let now: () -> Date

    private var watched: [Trigger.ID: Watched] = [:]
    private var interval: TimeInterval = 60
    private var loop: Task<Void, Never>?

    init(storage: Storage, claude: any ClaudeAnswering, jira: any ItemSource, github: any ItemSource = GitHubClient(), scripts: ScriptSource = ScriptSource(), calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = { .now }) {
        self.storage = storage
        self.jira = jira
        self.github = github
        self.scripts = scripts
        judge = StandingAnswerJudge(claude: claude)
        self.calendar = calendar
        self.now = now
    }

    deinit { loop?.cancel() }

    // MARK: TriggerWatching

    /// Calling this again also retries anything that was failing, for example after signing in.
    public func watch(_ triggers: [Trigger], everySeconds: Int) {
        adopt(triggers, everySeconds: everySeconds)
        startLoop()
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        watched = [:]
    }

    public func checkNow(_ id: Trigger.ID) async {
        guard let entry = watched[id], entry.trigger.isOn, entry.check == nil else { return }
        await check([id])
    }

    public func preview(_ trigger: Trigger) async -> TriggerPreview {
        func shown(_ result: Result<FoundList, CheckFailure>?) -> TriggerPreview {
            switch result {
            case .success(let list): TriggerPreview(matches: list.items.map { .init(id: $0.id, title: $0.title, url: $0.url, place: $0.event.repository.map(Place.repository)) })
            case .failure(let failure): TriggerPreview(problem: failure.message)
            case nil: TriggerPreview(problem: "Couldn’t check this.")
            }
        }
        switch trigger.when {
        case .jira(let query): return shown(await jira.matches([query])[query])
        case .github(let query): return shown(await github.matches([query])[query])
        case .agent: return TriggerPreview()
        case .schedule(let schedule):
            return TriggerPreview(nextRun: schedule.next(after: now(), lastRunDay: watched[trigger.id]?.memory.lastRunDay, in: calendar))
        case .command(let script, _):
            // Claude may have written this script. It runs once a person has turned it on, not before.
            guard let known = watched[trigger.id]?.trigger, known.isOn, case .command(script, _) = known.when else {
                return TriggerPreview(problem: "Redcar runs this script only once you turn the trigger on, so read it first.")
            }
            do {
                return shown(.success(FoundList(items: try await scripts.items(script))))
            } catch {
                return shown(.failure(CheckFailure(error)))
            }
        }
    }

    public func match(_ moment: Trigger.AgentCondition.Moment, text: String, agent: Agent, among triggers: [Trigger]) async -> Trigger? {
        await judge.pick(moment, text: text, agent: agent, among: triggers)
    }

    // MARK: The list

    func adopt(_ triggers: [Trigger], everySeconds: Int) {
        interval = TimeInterval(max(30, everySeconds))
        let kept = Set(triggers.map(\.id))
        for id in watched.keys where !kept.contains(id) {
            watched[id] = nil
            storage.remove(Self.file(id))
        }
        for trigger in triggers {
            var entry = watched[trigger.id] ?? Watched(trigger: trigger, memory: storage.load(TriggerMemory.self, Self.file(trigger.id)) ?? TriggerMemory())
            entry.trigger = trigger
            let before = entry.memory
            let subject = trigger.isOn ? trigger.when.subject : nil
            if entry.memory.subject != subject {
                entry.memory.forget()
                entry.memory.subject = subject
                entry.memory.since = trigger.isOn ? now() : nil
                (entry.lastChecked, entry.nextCheck, entry.problem, entry.failures, entry.check) = (nil, nil, nil, 0, nil)
            } else if entry.failures > 0 {
                entry.nextCheck = nil
            }
            // Checking more often than before should start now, not after the old wait.
            if let next = entry.nextCheck, entry.failures == 0 {
                entry.wait = wait(for: trigger)
                entry.nextCheck = min(next, now().addingTimeInterval(entry.wait))
            }
            watched[trigger.id] = entry
            if entry.memory != before {
                do { try save(trigger.id) } catch { watched[trigger.id]?.problem = Self.cannotSave }
            }
            refreshSchedule(trigger.id)
            sendStatus(trigger.id)
        }
    }

    private static let cannotSave = "Redcar couldn’t write to its own folder, so this won’t fire. Check that the disk isn’t full."

    private static func file(_ id: Trigger.ID) -> String { "triggers/\(id.uuidString).json" }

    private func save(_ id: Trigger.ID) throws {
        guard let memory = watched[id]?.memory else { return }
        try storage.save(memory, Self.file(id))
    }

    // MARK: When to check

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.wake() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// Starts what is due without waiting for it, and says how long to sleep.
    private func wake() -> TimeInterval {
        Task { await runDue() }
        let next = watched.values.lazy.filter { $0.trigger.isOn }.compactMap(\.nextCheck).min()
        // Never long: the Mac may sleep, or the clock change, in the meantime.
        return min(max(next?.timeIntervalSince(now()) ?? 30, 0.5), 30)
    }

    func runDue() async {
        let date = now()
        for id in watched.keys { runSchedule(id, at: date) }
        let due = watched.values.filter { $0.trigger.when.isChecked && $0.trigger.isOn && $0.check == nil && $0.isDue(at: date) }
        guard !due.isEmpty else { return }
        // Bring forward searches that are nearly due, so that they share a request.
        let early = date.addingTimeInterval(interval / 2)
        let joining = watched.values.filter { entry in
            guard entry.trigger.isOn, entry.check == nil, entry.failures == 0, let next = entry.nextCheck, next > date, next <= early else { return false }
            return due.contains { $0.trigger.when.isSameService(as: entry.trigger.when) }
        }
        await check((due + joining).map(\.trigger.id))
    }

    private func wait(for trigger: Trigger) -> TimeInterval {
        if case .command(_, let seconds) = trigger.when { return TimeInterval(max(10, seconds)) }
        return interval
    }

    // MARK: Checking

    private func check(_ ids: [Trigger.ID]) async {
        let token = UUID()
        var jiraQueries: [Trigger.ID: String] = [:], githubQueries: [Trigger.ID: String] = [:], scriptTexts: [Trigger.ID: String] = [:]
        for id in ids {
            guard let trigger = watched[id]?.trigger else { continue }
            switch trigger.when {
            case .jira(let query): jiraQueries[id] = query
            case .github(let query): githubQueries[id] = query
            case .command(let script, _): scriptTexts[id] = script
            case .agent, .schedule: continue
            }
            watched[id]?.check = token
            watched[id]?.wait = wait(for: trigger)
            watched[id]?.nextCheck = now().addingTimeInterval(wait(for: trigger))
        }
        async let jiraDone: Void = checkAll(jiraQueries, in: jira, token)
        async let githubDone: Void = checkAll(githubQueries, in: github, token)
        await withTaskGroup { group in
            for (id, script) in scriptTexts { group.addTask { await self.run(script, for: id, token) } }
        }
        _ = await (jiraDone, githubDone)
    }

    private func run(_ script: String, for id: Trigger.ID, _ token: UUID) async {
        do {
            try await finish(id, token, with: FoundList(items: scripts.items(script)), from: nil)
        } catch {
            fail(id, token, CheckFailure(error))
        }
    }

    private func checkAll(_ queries: [Trigger.ID: String], in source: any ItemSource, _ token: UUID) async {
        guard !queries.isEmpty else { return }
        let results = await source.matches(Array(queries.values))
        // At the same time, because one may take long to get ready to fire.
        await withTaskGroup { group in
            for (id, query) in queries { group.addTask { await self.finish(id, token, with: results[query], from: source) } }
        }
    }

    private func finish(_ id: Trigger.ID, _ token: UUID, with result: Result<FoundList, CheckFailure>?, from source: any ItemSource) async {
        do {
            guard let result else { throw CheckFailure("Couldn’t check this. Redcar will try again.") }
            try await finish(id, token, with: result.get(), from: source)
        } catch {
            fail(id, token, CheckFailure(error))
        }
    }

    /// Takes in one complete list. Anything not there last time is new.
    private func finish(_ id: Trigger.ID, _ token: UUID, with list: FoundList, from source: (any ItemSource)?) async throws {
        guard let entry = watched[id], entry.check == token else { return }
        // Another account's list is a new beginning, as if the trigger had just been turned on.
        let isSameAccount = list.account.isEmpty || entry.memory.account == nil || entry.memory.account == list.account
        let seen = isSameAccount ? entry.memory.seen : nil
        // Oldest first, the order in which they would have come up. Earlier versions remembered `id`.
        var new = seen.map { seen in list.items.reversed().filter { !seen.contains($0.lastingID) && !seen.contains($0.id) } } ?? []
        if let source, !new.isEmpty {
            new = try await source.addingDetails(to: new)
            guard watched[id]?.check == token else { return }
        }
        if !new.isEmpty, let willFire {
            await willFire(entry.trigger, new.map(\.event))
            guard watched[id]?.check == token else { return }
        }
        let before = entry.memory
        watched[id]?.memory.seen = Set(list.items.map(\.lastingID))
        if !list.account.isEmpty { watched[id]?.memory.account = list.account }
        watched[id]?.memory.matchCount = list.items.count
        if !new.isEmpty { watched[id]?.memory.lastFired = now() }
        if watched[id]?.memory != before {
            // On disk before anything happens, so a crash can't make it happen twice.
            do {
                try save(id)
            } catch {
                watched[id]?.memory = before
                throw CheckFailure(Self.cannotSave)
            }
        }
        watched[id]?.check = nil
        watched[id]?.failures = 0
        watched[id]?.problem = nil
        watched[id]?.lastChecked = now()
        sendStatus(id)
        for item in new { onFire?(entry.trigger, item.event) }
    }

    /// Leaves what was seen alone and waits longer each time, up to a quarter of an hour.
    private func fail(_ id: Trigger.ID, _ token: UUID, _ failure: CheckFailure) {
        guard let entry = watched[id], entry.check == token else { return }
        let usual = wait(for: entry.trigger)
        let backoff = min(usual * pow(2, Double(min(entry.failures, 10))), max(usual, 900))
        watched[id]?.check = nil
        watched[id]?.failures += 1
        watched[id]?.problem = failure.message
        watched[id]?.wait = max(backoff, failure.retryAfter ?? 0)
        watched[id]?.nextCheck = now().addingTimeInterval(max(backoff, failure.retryAfter ?? 0))
        sendStatus(id)
    }

    // MARK: Schedules

    private func runSchedule(_ id: Trigger.ID, at date: Date) {
        guard let entry = watched[id], entry.trigger.isOn, case .schedule(let schedule) = entry.trigger.when, let since = entry.memory.since else { return }
        defer { refreshSchedule(id) }
        guard let time = schedule.due(at: date, since: since, lastRunDay: entry.memory.lastRunDay, isMorningSummary: entry.trigger.then == .morningSummary, in: calendar) else { return }
        let day = Trigger.Schedule.name(of: time, in: calendar)
        watched[id]?.memory.lastRunDay = day
        watched[id]?.memory.lastFired = date
        do {
            try save(id)
        } catch {
            watched[id]?.memory = entry.memory
            watched[id]?.problem = Self.cannotSave
            sendStatus(id)
            return
        }
        watched[id]?.problem = nil
        refreshSchedule(id)
        sendStatus(id)
        let clock = time.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone))
        onFire?(entry.trigger, TriggerEvent(id: day, title: entry.trigger.name, summary: "Scheduled for \(clock)"))
    }

    private func refreshSchedule(_ id: Trigger.ID) {
        guard let entry = watched[id], case .schedule(let schedule) = entry.trigger.when else { return }
        let next = entry.trigger.isOn ? schedule.next(after: now(), lastRunDay: entry.memory.lastRunDay, in: calendar) : nil
        guard next != entry.nextCheck else { return }
        watched[id]?.nextCheck = next
        sendStatus(id)
    }

    // MARK: Status

    /// The times alone change with every check; those are sent at most twice a minute.
    private func sendStatus(_ id: Trigger.ID) {
        guard let entry = watched[id] else { return }
        let status = TriggerStatus(trigger: entry.trigger, lastChecked: entry.lastChecked, nextCheck: entry.trigger.isOn ? entry.nextCheck : nil, lastFired: entry.memory.lastFired, matchCount: entry.memory.matchCount, problem: entry.problem)
        if let sent = entry.sent, now().timeIntervalSince(sent.at) < 30, !entry.trigger.when.isSchedule {
            var timeless = sent.status
            (timeless.lastChecked, timeless.nextCheck) = (status.lastChecked, status.nextCheck)
            if timeless == status, (sent.status.lastChecked == nil) == (status.lastChecked == nil) { return }
        }
        if entry.sent?.status == status { return }
        watched[id]?.sent = (status, now())
        onStatus?(status)
    }
}

extension Trigger.Condition {
    /// What is being watched, leaving out how often.
    var subject: Self {
        if case .command(let script, _) = self { return .command(script: script, everySeconds: 0) }
        return self
    }

    var isChecked: Bool {
        switch self {
        case .jira, .github, .command: true
        case .agent, .schedule: false
        }
    }

    var isSchedule: Bool { if case .schedule = self { true } else { false } }

    func isSameService(as other: Self) -> Bool {
        switch (self, other) {
        case (.jira, .jira), (.github, .github): true
        default: false
        }
    }
}
#endif
