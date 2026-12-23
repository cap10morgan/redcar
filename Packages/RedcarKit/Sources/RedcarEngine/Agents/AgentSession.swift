#if os(macOS)
import Foundation
import RedcarModel

/// Who asked for something.
enum Requester: Hashable, Sendable {
    /// `device` is nil for someone at this Mac.
    case person(device: String?)
    case trigger(id: Trigger.ID, name: String)
    /// Redcar itself, when a usage limit has ended.
    case redcar

    /// Starts a sentence: "You stopped …", "Sam’s iPhone stopped …".
    var name: String {
        switch self {
        case .person(nil): "You"
        case .person(let device?): device
        case .trigger(_, let name): "“\(name)”"
        case .redcar: "Redcar"
        }
    }

    /// Ends one: "Stopped by you".
    var nameAtEnd: String { self == .person(device: nil) ? "you" : name }
    var triggerID: Trigger.ID? { if case .trigger(let id, _) = self { id } else { nil } }
    var triggerName: String? { if case .trigger(_, let name) = self { name } else { nil } }
}

/// What a session needs from the engine around it.
@MainActor
protocol AgentSessionOwner: AnyObject {
    var claudePath: String { get }
    func agentChanged(_ agent: Agent)
    func transcriptChanged(_ id: Agent.ID, _ items: [TranscriptItem])
    @discardableResult
    func record(_ kind: Activity.Kind, _ text: String, agent: Agent.ID?, trigger: Trigger.ID?) -> Activity
    /// Makes the agent's own worktree, or returns nil if the project can't have one.
    func makeWorktree(for agent: Agent, slug: String) async throws -> Worktree?
    /// What to ask a person before Claude Code may start in the agent's folder, if anything.
    func folderQuestion(for agent: Agent, environment: [String: String]) async -> (request: Agent.Request, folder: FolderRequest)?
    func allow(_ folder: FolderRequest, in project: String)
    /// It asks something a standing answer may cover. Never called for permissions, plans or starts.
    /// Returns whether one is being looked for; `answerWasSought` then tells the session when that is over.
    func agentAsked(_ session: AgentSession, requestID: String, text: String) -> Bool
    func agentEnded(_ session: AgentSession, _ moment: Trigger.AgentCondition.Moment, text: String)
    /// It stopped working for whatever reason, so another may have its place.
    func agentPaused(_ session: AgentSession)
    func processEnded(_ session: AgentSession)
    /// Claude Code no longer has its conversation, so somebody else has to do this. Returns whether that is arranged.
    func hasNoConversation(_ session: AgentSession, for errands: [PendingWork.Errand]) -> Bool
}

/// Runs one agent: turns what Claude Code reports into the agent's state and transcript, and what
/// people say into what Claude Code expects.
///
/// The Claude process is only a means. It is started when there is something to say, ended after a
/// while with nothing to do, and may die at any time; the conversation goes on with `--resume`.
@MainActor
final class AgentSession {
    struct Timing: Sendable {
        /// How long an idle Claude process, which takes a few hundred megabytes, is kept for a quick reply.
        var idleLimit: Duration = .seconds(600)
        /// How long Stop waits for Claude Code to stop by itself.
        var stopPatience: Duration = .seconds(5)
        var controlPatience: Duration = .seconds(15)
    }

    private(set) var agent: Agent
    private(set) var work: PendingWork
    let transcript: Transcript

    private let disk: Disk
    private let launcher: ClaudeLauncher
    private let timing: Timing
    private let now: @Sendable () -> Date
    private weak var owner: (any AgentSessionOwner)?

    // The running process, if any. All of this is meaningless once it ends.
    private var process: ClaudeProcess?
    private var listening: Task<Void, Never>?
    /// Ends the process of a Redcar that was cut off. Until that is done, no other may start.
    private var endingLeftover: Task<Void, Never>?
    private var launching: Task<Void, Never>?
    private var isTurnOpen = false
    /// Claude Code said it has nothing left to do.
    private var isIdle = false
    /// Counts turns, so that a slow decision about one isn't applied to the next.
    private(set) var turnNumber = 0
    /// The latest result, until another turn begins.
    private var lastResult: ClaudeMessage.Result?
    /// Messages written to the process that it hasn't started on.
    private var inFlight: [String] = []
    private var reportsSentMessages = false
    /// Everything Claude Code is waiting for an answer to. The first is the agent's `request`.
    private var prompts: [ClaudeMessage.ToolRequest] = []
    /// A yes to something Claude Code asked before it was restarted. It asks again, and if that is exactly the
    /// same, the person has answered it already.
    private var givenYes: (permission: Agent.Permission, always: Bool)?
    /// When each block of text that is being written began. The text itself is in the transcript.
    private var drafts: [ClaudeMessage.DraftKey: Date] = [:]
    private var openTools: [String: TranscriptItem] = [:]
    /// Commands under way that make a pull request.
    private var makingPullRequest: [String: String] = [:]
    /// What subagents reported, by the tool call that started them.
    private var reports: [String: String] = [:]
    private var blockCounts: [String: Int] = [:]
    private var lastText = ""
    private var backgroundTasks: [ClaudeMessage.BackgroundTask] = []
    private var checkBacks = CheckBacks()
    /// Something in the background is done, which Claude may take a turn for by itself.
    private var backgroundHasNews = false
    private var limit: ClaudeMessage.Limit?
    private var contextTokens: Double?
    private var contextModel: String?
    private var contextWindow: Double?
    private var reportedTotalCost = 0.0
    private var controls: [String: CheckedContinuation<JSONValue, any Error>] = [:]
    private var controlCount = 0

    private var stopping: Stopping?
    /// End the process when the current turn does.
    private var endsAfterTurn = false
    private var isQuitting = false
    /// Its files may be gone or belong to a successor, so nothing may be written any more.
    private var isClosed = false
    private var idleTimer: Task<Void, Never>?
    private var saveTimer: Task<Void, Never>?

    private struct Stopping {
        var actor: Requester
        /// Messages that were waiting when Stop was pressed. Later ones still count.
        var dropped: Set<String>
        var timer: Task<Void, Never>?
        /// The process was told to go, so its exit ends the turn and nothing it still says does.
        var awaitsExit = false
    }

    init(_ saved: SavedAgent, isNew: Bool, disk: Disk, launcher: ClaudeLauncher, timing: Timing, now: @escaping @Sendable () -> Date, owner: any AgentSessionOwner) {
        agent = saved.agent
        work = saved.work
        self.disk = disk
        self.launcher = launcher
        self.timing = timing
        self.now = now
        self.owner = owner
        transcript = Transcript(disk: disk, agent: saved.agent.id, isNew: isNew, now: now())
        transcript.onChange = { [weak self] items in
            guard let self else { return }
            self.owner?.transcriptChanged(self.agent.id, items)
        }
        if isNew { save() } else { recover() }
    }

    /// An agent that was working when Redcar quit was cut off. One that was waiting still is: its
    /// question can be answered, only by a different road (see `answerAfterRestart`).
    private func recover() {
        syncQueuedMessages()
        askInsteadOfWaitingForProject()
        // Builds before 4 said who stopped it only in words.
        if work.isHeld == nil, agent.state == .stopped, agent.activity.hasPrefix("Stopped by ") || agent.activity.hasPrefix("Not started: ") { work.isHeld = true }
        if let request = agent.request { answerWasSought(requestID: request.id) }
        update(touching: false) { $0.isScheduled = nil }
        // With a copy of these files, it may be at work for the Redcar that has the originals.
        if let leftover = work.process, leftover.isOrphan {
            endingLeftover = Task { [weak self] in
                await leftover.end()
                self?.work.process = nil
                self?.save()
            }
        }
        guard agent.state == .working else { return }
        update {
            $0.state = .stopped
            $0.request = nil
            $0.activity = "Redcar quit while it was working"
        }
    }

    /// 1.0 had agents wait until someone added the project for their repository.
    private func askInsteadOfWaitingForProject() {
        guard let repository = work.start?.repository else { return }
        let place = Place.isRepository(repository) ? Place.repository(repository) : nil
        work.start?.repository = nil
        setPlace(place, search: .init(asksFirst: true))
        guard case .start(let prompt)? = agent.request?.kind else { return }
        let why = "\(repository) wasn’t one of your projects. Redcar can clone it now, or work somewhere else."
        let request = Agent.Request(kind: .place(.init(prompt: prompt, why: why, suggestions: place.map { [.init($0)] } ?? [])))
        update(touching: false) {
            $0.request = request
            $0.activity = AgentWords.asking(request)
        }
    }

    var isLive: Bool { process != nil || (launching != nil && launching?.isCancelled == false) }
    /// Whether there is anything left for `--resume` or a fresh start to work with.
    var canContinue: Bool { work.start != nil || agent.claudeSession != nil }

    // MARK: - Changing and saving

    private func update(touching: Bool = true, _ change: (inout Agent) -> Void) {
        var next = agent
        change(&next)
        guard next != agent, !isClosed else { return }
        // What it is doing changes all the time and isn't worth a write each time.
        var quiet = next
        quiet.activity = agent.activity
        quiet.contextUsed = agent.contextUsed
        let isMinor = quiet == agent && next.state == .working
        if touching { next.updatedAt = now() }
        agent = next
        owner?.agentChanged(next)
        if isMinor { saveSoon() } else { save() }
    }

    private func save() {
        saveTimer?.cancel()
        saveTimer = nil
        guard !isClosed else { return }
        disk.save(SavedAgent(agent: agent, work: work), SavedAgent.path(agent.id))
    }

    private func saveSoon() {
        guard saveTimer == nil else { return }
        saveTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func syncQueuedMessages() {
        let waiting = work.outbox.filter { !$0.isInTranscript }.map(\.text)
        update(touching: false) { $0.queuedMessages = waiting }
    }

    func retitle(_ title: String) { update(touching: false) { $0.title = title } }
    /// Whether it still has no folder, without which it can't begin.
    var needsPlace: Bool { work.start?.search != nil }

    /// Where it is to work, as far as that is known. `search` is what counts until that is a folder.
    func setPlace(_ place: Place?, because reason: String? = nil, search: PendingWork.Search? = nil) {
        work.start?.search = search
        update(touching: false) {
            $0.projectPath = place?.text ?? ""
            $0.workingPath = $0.projectPath
            $0.projectReason = reason
            if let request = $0.request {
                $0.activity = AgentWords.asking(request, in: place)
            } else if $0.state == .queued {
                $0.activity = queuedActivity
            }
        }
        save()
    }

    /// What is done about its place while it is queued.
    func showSearch(_ activity: String) {
        guard agent.state == .queued else { return }
        update(touching: false) { $0.activity = activity }
    }

    func askWhere(_ question: Agent.PlaceQuestion) { ask(Agent.Request(kind: .place(question))) }
    func askToStart() { ask(Agent.Request(kind: .start(prompt: work.start?.prompt ?? ""))) }
    /// Another agent does its job somewhere else now, which is enough once. This one doesn't go on by itself.
    func wasStartedOver() {
        work.parkedQuestions = nil
        update(touching: false) { $0.projectReason = nil; $0.limitedUntil = nil }
    }
    /// Someone said yes to starting it, wherever that will be.
    func startIsWanted() { work.start?.search?.asksFirst = false }
    func markRead() { update(touching: false) { $0.isUnread = false } }
    func setChanges(_ changes: Agent.ChangeCount?) { update(touching: false) { $0.changes = changes } }
    func setUnpushed(_ unpushed: Agent.Unpushed?) { update(touching: false) { $0.unpushed = unpushed } }
    /// Whether `agent.workingPath` is where it works: not before it has started, and has its worktree.
    var isInItsFolder: Bool { agent.workingPath.hasPrefix("/") && work.start.map { !$0.needsWorktree && agent.state == .working } ?? true }
    func setPullRequest(_ pull: Agent.PullRequest?) { update(touching: false) { $0.pullRequest = pull } }

    func remember(pullRequest: PullRequestAddress) {
        guard !pullRequests.contains(pullRequest) else { return }
        work.pullRequests = (work.pullRequests ?? []) + [pullRequest]
        save()
    }

    /// The pull requests it made, as far as that is known.
    var pullRequests: [PullRequestAddress] { [agent.pullRequest.flatMap { PullRequestAddress($0.url) }].compactMap(\.self) + (work.pullRequests ?? []) }

    /// No standing answer came of it, so the question is the person's.
    func answerWasSought(requestID: String) {
        guard let request = agent.request, request.id == requestID, request.isBeingChecked else { return }
        update(touching: false) { $0.request?.isBeingChecked = false }
        recordAsked()
    }

    private func recordAsked() {
        let words = switch agent.request?.kind {
        case .start: "wants to start"
        case .place: "needs to know which project to work in"
        default: "is waiting for you"
        }
        owner?.record(.asked, "\(agent.title) \(words)", agent: agent.id, trigger: nil)
    }

    func countAutomaticAnswer(by trigger: Trigger.ID) {
        work.automaticAnswers += 1
        work.repliers = (work.repliers ?? []) + [trigger]
        save()
    }

    func note(_ text: String) { transcript.add(.note(text), at: now()) }

    // MARK: - Starting

    /// Waits its turn. The engine calls `begin` when there is room.
    func enqueue() {
        work.queuedAt = now()
        update {
            $0.state = .queued
            $0.request = nil
            $0.activity = queuedActivity
            $0.limitedUntil = nil
        }
    }

    private var queuedActivity: String { AgentWords.queued(needsPlace: needsPlace) }

    /// Starts, or carries on where it was cut off.
    func begin() {
        work.queuedAt = nil
        setWorking(work.start?.needsWorktree == true ? "Preparing a worktree" : process == nil ? "Starting Claude Code" : "Thinking")
        wake()
    }

    /// Makes sure a process is running and has been told everything it should know.
    private func wake() {
        idleTimer?.cancel()
        beginTurn()
        if process != nil { return flushOutbox() }
        guard launching == nil || launching?.isCancelled == true else { return }
        let previous = launching
        launching = Task { [weak self] in
            // A start that was stopped halfway may still be making its worktree.
            await previous?.value
            await self?.launch()
        }
    }

    private func launch() async {
        await endingLeftover?.value
        guard !Task.isCancelled else { return }
        do {
            if let start = work.start, !start.isInTranscript {
                work.start?.isInTranscript = true
                transcript.add(.user(text: start.prompt, answeredBy: triggerThatStartedIt, imageCount: start.images.count), at: now())
            }
            if let start = work.start, start.needsWorktree {
                try await prepareWorktree(slug: start.slug)
                guard !Task.isCancelled else { return }
                update { $0.activity = "Starting Claude Code" }
            }
            guard let executable = await launcher.locate(owner?.claudePath ?? "") else {
                throw HostError("Couldn’t find Claude Code. Install it, or set where it is in Settings, then press Resume.")
            }
            let environment = await launcher.environment()
            let question = await owner?.folderQuestion(for: agent, environment: environment)
            guard !Task.isCancelled else { return }
            if let question {
                launching = nil
                isTurnOpen = false
                work.folderRequest = question.folder
                return ask(question.request)
            }
            try start(executable: executable, environment: environment)
            launching = nil
            flushOutbox()
        } catch {
            guard !Task.isCancelled else { return }
            launching = nil
            isTurnOpen = false
            fail((error as? ClaudeProcess.LaunchFailure)?.message ?? error.localizedDescription)
        }
    }

    private var triggerThatStartedIt: String? {
        if case .trigger(_, let name, _, _) = agent.reason { name } else { nil }
    }

    private func prepareWorktree(slug: String) async throws {
        guard let owner else { return }
        let worktree = try await owner.makeWorktree(for: agent, slug: slug)
        // Even if it was stopped meanwhile, remember the folder so that it can be used or removed.
        work.start?.needsWorktree = false
        if let worktree {
            update { $0.workingPath = worktree.path; $0.branch = worktree.branch }
        } else {
            transcript.add(.note("Working in the project folder itself, because it isn’t a git repository."), at: now())
        }
        save()
    }

    static let instructions = """
        You are running inside Redcar, a Mac app that manages several Claude Code agents for one person. \
        They see your messages in the app and may answer from a phone, minutes or hours later. \
        Whenever you need a decision, a preference or missing information, ask with the AskUserQuestion tool \
        and offer the likely answers as options. There is no terminal: never wait for typed input, never start \
        an interactive program, and never ask them to look at a terminal. End each turn with a short summary of what you did.
        """

    /// Claude Code takes on changed settings in the middle of a session, hooks included. Checking out a pull
    /// request would be enough to run its commands. Turned down here, they are asked about at the next start.
    static let settings = #"{"hooks":{"ConfigChange":[{"matcher":"project_settings|local_settings","hooks":[{"type":"command","command":"exit 2"}]}]}}"#

    private func start(executable: String, environment: [String: String]) throws {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--permission-prompt-tool", "stdio", "--include-partial-messages",
                         "--append-system-prompt", Self.instructions, "--settings", Self.settings,
                         "--permission-mode", agent.permissionMode.rawValue]
        if let model = agent.model { arguments += ["--model", model] }
        if let effort = agent.effort { arguments += ["--effort", effort.rawValue] }
        if work.start == nil, let session = agent.claudeSession {
            arguments += ["--resume", session]
        } else {
            // Claude never answered the opening prompt, so there is nothing to resume. A new id,
            // because an id can't be used for two starts.
            arguments += ["--session-id", UUID().uuidString.lowercased()]
        }
        var environment = environment
        environment["CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"] = "1"

        let process = try ClaudeProcess(.init(
            executable: executable, arguments: arguments + launcher.extraArguments,
            environment: environment, folder: agent.workingPath
        ))
        self.process = process
        work.process = KnownProcess(process.processID)
        save()
        forgetProcessState()
        listening = Task { [weak self] in
            for await event in process.events {
                guard let self, self.process === process else { return }
                switch event {
                case .message(let message): self.receive(message)
                case .exited(let exit): self.processExited(exit)
                }
            }
        }
        if let start = work.start {
            let id = UUID().uuidString.lowercased()
            inFlight.append(id)
            process.send(ClaudeInput.user(text: start.prompt, images: start.images, uuid: id))
        }
    }

    private func forgetProcessState() {
        lastResult = nil
        isIdle = false
        inFlight = []
        reportsSentMessages = false
        prompts = []
        drafts = [:]
        openTools = [:]
        makingPullRequest = [:]
        reports = [:]
        blockCounts = [:]
        backgroundTasks = []
        backgroundHasNews = false
        checkBacks = CheckBacks()
        limit = nil
        reportedTotalCost = 0
        endsAfterTurn = false
    }

    private func setWorking(_ activity: String) {
        update {
            $0.state = .working
            $0.request = nil
            $0.activity = activity
            $0.isUnread = false
            $0.limitedUntil = nil
        }
    }

    // MARK: - Going back to its pull request

    /// Whether there is a conversation to go on with, and the folder it is about.
    var canGoBack: Bool {
        var isFolder: ObjCBool = false
        return work.start == nil && agent.claudeSession != nil && FileManager.default.fileExists(atPath: agent.workingPath, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// A person stopped it, or is doing so, and has said nothing since.
    var isHeld: Bool { work.isHeld == true }

    func timesSentBack(by trigger: Trigger.ID) -> Int { work.sentBack?.count { $0 == trigger } ?? 0 }

    /// Something happened to a pull request it made. What waits for a yes or a choice goes on waiting, and comes first.
    /// A question in words is put aside, because this isn't the answer to it, and is asked again afterwards.
    func sendBack(for errand: PendingWork.Errand) {
        work.sentBack = (work.sentBack ?? []) + [errand.trigger]
        let isPutAside = work.openQuestion != nil
        if let question = work.openQuestion {
            work.openQuestion = nil
            work.parkedQuestions = (work.parkedQuestions ?? []) + [.init(request: question, asked: work.lastQuestion)]
        }
        var intro = "This is about a pull request you made. Before you change anything, make sure that its branch is checked out here, and keep any other work you find in this folder."
        if agent.state == .stopped { intro += " You were interrupted in what you did before. Carry on with that when this is done." }
        if work.parkedQuestions != nil { intro += " What you asked me before is still open. I’ll answer it after this, so don’t ask it again." }
        // Claude Code sees a command only at the very beginning.
        let prompt = errand.job.plan.prompt, text = prompt.hasPrefix("/") ? prompt : intro + "\n\n" + prompt
        let isAsking = agent.state == .waiting && agent.request?.isAnsweredByChoice == true
        let isIdle = !isTurnOpen && !isAsking && agent.state != .queued && launching == nil
        let message = PendingWork.Outgoing(text: text, answeredBy: errand.name, isInTranscript: isIdle)
        work.outbox.append(message)
        var errand = errand
        errand.message = message.id
        work.errands = (work.errands ?? []) + [errand]
        if isIdle { transcript.add(.user(text: text, answeredBy: errand.name, imageCount: 0), at: now()) }
        if isPutAside { note("It asks its question again when it is done with this.") }
        syncQueuedMessages()
        save()
        if isIdle { return enqueue() }
        // Its own turn, such as after a background command, went on beside the question.
        if agent.state == .waiting, !isAsking { setWorking("Thinking") }
        if process != nil { flushOutbox() }
    }

    /// Asks again what was put aside. A new id, because it is news once more.
    private func askParkedQuestion() -> Bool {
        guard let parked = work.parkedQuestions?.popLast() else { return false }
        if work.parkedQuestions?.isEmpty == true { work.parkedQuestions = nil }
        var question = parked.request
        question.id = UUID().uuidString
        work.openQuestion = question
        work.askedAgain = question.id
        work.lastQuestion = parked.asked
        showAgain(question)
        save()
        return true
    }

    /// Hands what it was sent back for to someone else, if Claude Code no longer has its conversation.
    func passOnErrands() {
        guard agent.claudeSession == nil, work.start == nil, let errands = work.errands, !errands.isEmpty else { return }
        guard owner?.hasNoConversation(self, for: errands) == true else { return }
        work.errands = nil
        save()
    }

    // MARK: - Messages from people and triggers

    /// Sends a message now, or lines it up behind the work in progress.
    private func send(_ text: String, images: [Data] = [], from actor: Requester) {
        // What it asked before Redcar was restarted is still to be answered, and the message comes after that.
        let isAsking = agent.state == .waiting && prompts.isEmpty && agent.request?.isAnsweredByChoice == true
        let isBusy = isTurnOpen || agent.state == .queued || isAsking
        // The opening prompt comes first, if it hasn't been shown yet.
        let showsNow = !isBusy && work.start?.isInTranscript != false
        var inFull: String?
        if let question = work.openQuestion, question.id == work.askedAgain, case .message(let asked) = question.kind, !text.hasPrefix("/") {
            inFull = "You asked me earlier: “\(asked)”\n\nMy answer: \(text)"
        }
        work.outbox.append(.init(text: text, inFull: inFull, images: images, answeredBy: actor.triggerName, isInTranscript: showsNow))
        if showsNow {
            transcript.add(.user(text: text, answeredBy: actor.triggerName, imageCount: images.count), at: now())
        }
        // Whatever is said to it now is the answer, unless it is taken back.
        if let question = work.openQuestion {
            work.openQuestion = nil
            work.answeredQuestion = showsNow ? nil : question
        }
        syncQueuedMessages()
        save()
        if agent.state == .queued || isAsking { return }
        // The engine finds its place first.
        if needsPlace {
            startIsWanted()
            return enqueue()
        }
        // A permission or plan is still waiting for its yes or no; the message comes after it.
        if !isBusy || agent.state == .waiting && prompts.isEmpty { setWorking(process == nil ? "Starting Claude Code" : "Thinking") }
        wake()
    }

    private func flushOutbox() {
        guard let process else { return }
        for message in work.outbox where !inFlight.contains(message.id) {
            inFlight.append(message.id)
            process.send(ClaudeInput.user(text: message.inFull ?? message.text, images: message.images, uuid: message.id))
        }
    }

    private func pickedUp(_ id: String) {
        inFlight.removeAll { $0 == id }
        guard let i = work.outbox.firstIndex(where: { $0.id == id }) else { return }
        let message = work.outbox.remove(at: i)
        if work.errands?.contains(where: { $0.message == id }) != true { work.answeredQuestion = nil }
        if !message.isInTranscript {
            transcript.add(.user(text: message.text, answeredBy: message.answeredBy, imageCount: message.images.count), at: now())
        }
        syncQueuedMessages()
        save()
    }

    /// Takes back messages Claude never read. Their words stay in the transcript, so nothing written is lost.
    private func dropQueued(_ ids: Set<String>) {
        for message in work.outbox where ids.contains(message.id) {
            if message.text != Self.carryOn { transcript.add(.note("Not sent: \(message.text)"), at: now()) }
        }
        work.outbox.removeAll { ids.contains($0.id) }
        work.errands?.removeAll { ids.contains($0.message) }
        inFlight.removeAll { ids.contains($0) }
        syncQueuedMessages()
        save()
    }

    /// Returns the images that went with it.
    func unqueue(_ text: String) async throws -> [Data] {
        let taken = HostError("Claude has already picked that message up.")
        guard let message = work.outbox.last(where: { !$0.isInTranscript && $0.text == text }) else { throw taken }
        if inFlight.contains(message.id), process != nil {
            let response = try await control("cancel_async_message", ["message_uuid": .string(message.id)])
            guard response["cancelled"]?.bool == true else { throw taken }
        }
        work.outbox.removeAll { $0.id == message.id }
        work.errands?.removeAll { $0.message == message.id }
        inFlight.removeAll { $0 == message.id }
        syncQueuedMessages()
        if let question = work.answeredQuestion, work.errands?.isEmpty == false {
            // It is on its way back to its pull request, so this is asked after that.
            work.answeredQuestion = nil
            work.parkedQuestions = (work.parkedQuestions ?? []) + [.init(request: question, asked: work.lastQuestion)]
        } else if let question = work.answeredQuestion, agent.queuedMessages.isEmpty {
            work.answeredQuestion = nil
            work.openQuestion = question
            if agent.state == .working, stopping == nil { showAgain(question) }
        }
        save()
        settleIfDone()
        return message.images
    }

    private static let carryOn = "Continue where you left off."

    /// Lines the agent up to carry on after a stop, a failure or a restart.
    func resume(by actor: Requester) throws {
        guard agent.state == .stopped || agent.state == .failed else { return }
        guard canContinue else {
            throw HostError("Claude Code no longer has this conversation, so it can’t be continued. Start a new agent instead.")
        }
        personSpoke(actor, inWords: false)
        startIsWanted()
        // With messages still unsent there is no need for a made-up one.
        if work.start == nil, work.outbox.isEmpty {
            work.outbox.append(.init(text: Self.carryOn, isInTranscript: true))
        }
        if work.start == nil { transcript.add(.note("Resumed by \(actor.nameAtEnd)"), at: now()) }
        enqueue()
    }

    /// A yes to a permission says nothing new: the triggers that have had their say stay quiet.
    private func personSpoke(_ actor: Requester, inWords: Bool = true) {
        guard case .person = actor else { return }
        work.automaticAnswers = 0
        work.sentBack = nil
        work.isHeld = nil
        if inWords { work.repliers = nil }
    }

    // MARK: - Answers

    /// `requestID` names the request being answered. Without one, a text is an ordinary message and
    /// anything else is refused: a yes must never land on a question the person didn't see.
    func reply(_ reply: Reply, requestID: String?, from actor: Requester) throws {
        let gone = HostError("That request is no longer open. It was answered or withdrawn in the meantime.")
        if requestID == nil {
            switch agent.request?.kind {
            case .start: throw HostError("This agent hasn’t started yet. Choose whether to start it first.")
            case .place: throw HostError("This agent hasn’t started yet. Choose its project first.")
            default: break
            }
        }
        guard let requestID else {
            guard case .text(let text, let images) = reply else { throw gone }
            guard !text.trimmed.isEmpty || !images.isEmpty else { throw HostError("Write a message first.") }
            // A process that has just said so may take a moment to end.
            guard canContinue || isTurnOpen else {
                throw HostError("Claude Code no longer has this conversation, so it can’t be continued. Start a new agent instead.")
            }
            personSpoke(actor)
            return send(text, images: images, from: actor)
        }
        guard let request = agent.request, request.id == requestID else { throw gone }
        if case .trigger = actor, request.asked() == nil { throw HostError("Only a person can answer this.") }
        let answer = try CheckedAnswer(reply, to: request)
        if let folder = work.folderRequest, folder.id == requestID {
            work.folderRequest = nil
            guard case .yes = answer else {
                showStopped(by: actor, "Not started: \(actor.nameAtEnd) said no to the folder’s own settings")
                if work.parkedQuestions != nil { note("What it asked you before is still open, and comes back when it carries on.") }
                if answer.hasOwnWords {
                    // There is no Claude to tell yet. It hears this first when it does start.
                    work.outbox.append(.init(text: answer.words, images: answer.images, isInTranscript: false))
                    syncQueuedMessages()
                    save()
                }
                return
            }
            owner?.allow(folder, in: agent.projectPath)
            // It looks again first, in case something has changed since.
            setWorking("Starting Claude Code")
            return wake()
        }
        let isLivePrompt = process != nil && prompts.contains { $0.id == requestID }
        if case .plan = request.kind, case .yes = answer, !isLivePrompt {
            // The plan's own approval would have left plan mode.
            update { $0.permissionMode = .manual }
        }
        personSpoke(actor, inWords: answer.hasOwnWords)
        if isLivePrompt, let prompt = prompts.first(where: { $0.id == requestID }) {
            respond(to: prompt, with: answer, from: actor)
        } else if case .message = request.kind {
            send(answer.words, images: answer.images, from: actor)
        } else {
            answerAfterRestart(request, answer, from: actor)
        }
    }

    private func respond(to prompt: ClaudeMessage.ToolRequest, with answer: CheckedAnswer, from actor: Requester) {
        guard let process else { return }
        var says: String?
        switch (prompt.tool, answer) {
        case ("AskUserQuestion", .choices(let answers)):
            process.send(ClaudeInput.answer(prompt, answers: answers))
            says = answer.words
        case ("AskUserQuestion", .words(let text, _)):
            let questions = AgentWords.questions(in: prompt.input)
            sendImagesAhead(answer.images)
            if questions.count == 1, let question = questions.first, !text.trimmed.isEmpty {
                process.send(ClaudeInput.answer(prompt, answers: [question.text: text]))
            } else {
                process.send(ClaudeInput.answer(prompt, answers: [:], response: text.trimmed.isEmpty ? "See the image I sent." : text))
            }
            says = text
        case ("AskUserQuestion", _):
            let text = answer.words == "No." ? "I’d rather not answer that. Use your best judgement, or carry on without it." : answer.words
            process.send(ClaudeInput.deny(prompt, message: text))
            says = text
        case (_, .yes(let always)):
            process.send(ClaudeInput.allow(prompt, adding: always ? AgentWords.alwaysRule(in: prompt) : nil))
        case (_, .no(let reason)):
            let fallback = prompt.tool == "ExitPlanMode" ? "Don’t start yet. Ask me what to change in the plan." : "No, don’t do that."
            process.send(ClaudeInput.deny(prompt, message: reason ?? fallback))
            says = reason
        case (_, .words(let text, _)):
            sendImagesAhead(answer.images)
            process.send(ClaudeInput.deny(prompt, message: text.trimmed.isEmpty ? "See the image I sent." : text))
            says = text
        case (_, .choices): return
        }
        if let says {
            transcript.add(.user(text: says, answeredBy: actor.triggerName, imageCount: answer.images.count), at: now())
        }
        prompts.removeAll { $0.id == prompt.id }
        if case .yes = answer, prompt.tool != "ExitPlanMode" {
            showNextRequest(otherwise: AgentWords.activity(for: prompt.tool, input: prompt.input, folder: agent.workingPath))
        } else {
            showNextRequest(otherwise: "Thinking")
        }
    }

    /// An answer can't hold images, so they go in a message that Claude reads together with it.
    private func sendImagesAhead(_ images: [Data]) {
        guard !images.isEmpty else { return }
        work.outbox.append(.init(text: "Images for my answer:", images: images, isInTranscript: true))
        flushOutbox()
    }

    /// The process that asked has gone, and Claude Code does not ask again after `--resume`. A message
    /// that repeats the question does the job.
    private func answerAfterRestart(_ request: Agent.Request, _ answer: CheckedAnswer, from actor: Requester) {
        // Ahead of what was written for later.
        work.outbox.insert(.init(text: answer.repeating(request), images: answer.images, answeredBy: actor.triggerName, isInTranscript: true), at: 0)
        transcript.add(.user(text: answer.words, answeredBy: actor.triggerName, imageCount: answer.images.count), at: now())
        setWorking("Starting Claude Code")
        if case .permission(let permission) = request.kind, case .yes(let always) = answer { givenYes = (permission, always) }
        wake()
    }

    /// Shows the oldest thing Claude Code is waiting for, or goes back to work.
    private func showNextRequest(otherwise activity: String) {
        guard let prompt = prompts.first else {
            if let question = work.openQuestion {
                if agent.request?.id != question.id { showAgain(question) }
            } else if agent.request != nil || agent.state != .working { setWorking(activity) }
            return settleIfDone()
        }
        guard agent.request?.id != prompt.id else { return }
        let kind: Agent.Request.Kind
        switch prompt.tool {
        case "AskUserQuestion":
            let questions = AgentWords.questions(in: prompt.input)
            guard !questions.isEmpty else {
                // Nothing to show anyone, and Claude would wait for ever.
                process?.send(ClaudeInput.deny(prompt, message: "The question arrived empty. Ask it again."))
                prompts.removeFirst()
                return showNextRequest(otherwise: activity)
            }
            kind = .questions(questions)
        case "ExitPlanMode":
            let plan = prompt.input["plan"]?.string?.trimmed ?? ""
            kind = .plan(plan.isEmpty ? "Claude has finished planning and wants to start." : plan)
        default:
            kind = .permission(AgentWords.permission(for: prompt))
        }
        ask(Agent.Request(id: prompt.id, kind: kind))
    }

    private func ask(_ request: Agent.Request) {
        var request = request
        if let text = request.asked(in: agent.outcome) {
            work.lastQuestion = text
            request.isBeingChecked = owner?.agentAsked(self, requestID: request.id, text: text) ?? false
        }
        switch request.kind {
        case .message(let text):
            // Asked by Claude itself after all, so once is enough.
            work.parkedQuestions?.removeAll { if case .message(let before) = $0.request.kind { ClosingQuestion.isSame(before, text) } else { false } }
            if work.parkedQuestions?.isEmpty == true { work.parkedQuestions = nil }
            work.openQuestion = request
            work.answeredQuestion = nil
        // Claude has moved on to another decision.
        case .questions, .plan:
            work.openQuestion = nil
            work.answeredQuestion = nil
        case .permission, .start, .place: break
        }
        show(request)
        if !request.isBeingChecked { recordAsked() }
        owner?.agentPaused(self)
        save()
    }

    private func show(_ request: Agent.Request) {
        update {
            $0.state = .waiting
            $0.request = request
            $0.activity = AgentWords.asking(request, in: $0.place)
        }
    }

    /// Something else came up after it asked, and is over. Nobody has answered yet.
    private func showAgain(_ question: Agent.Request) {
        var question = question
        question.isBeingChecked = false
        show(question)
    }

    // MARK: - Stopping

    /// Ends the current turn and keeps the conversation. With `ending`, ends the process too, and also if
    /// Claude has arranged to come back to this: it would start again with nobody having asked.
    func stop(by actor: Requester, ending: Bool) {
        endsAfterTurn = endsAfterTurn || ending || checkBacks.last != nil
        if stopping != nil { return }
        if isTurnOpen, let process {
            stopping = Stopping(actor: actor, dropped: Set(work.outbox.map(\.id) + inFlight))
            // At once, in case Redcar quits before Claude has stopped.
            if case .person = actor { work.isHeld = true }
            work.openQuestion = nil
            update { $0.activity = "Stopping"; $0.request = nil; $0.state = .working }
            guard lastResult == nil else {
                // Only its subagents are still at work, and an interrupt doesn't reach them.
                stopping?.awaitsExit = true
                process.terminate()
                return
            }
            process.send(ClaudeInput.control("interrupt", id: nextControlID(), ["cancel_queued": true]))
            stopping?.timer = Task { [weak self, patience = timing.stopPatience] in
                try? await Task.sleep(for: patience)
                guard !Task.isCancelled else { return }
                // It isn't listening. `processExited` finishes the job.
                self?.process?.terminate(insistAfter: .seconds(1))
            }
            return
        }
        if let launching {
            launching.cancel()
            isTurnOpen = false
        }
        switch agent.state {
        case .working, .waiting, .queued:
            let hadStarted = work.start == nil
            dropQueued(Set(work.outbox.map(\.id)))
            showStopped(by: actor, hadStarted ? "Stopped by \(actor.nameAtEnd)" : "Stopped by \(actor.nameAtEnd) before it started")
        case .finished, .failed, .stopped:
            if agent.isScheduled == true {
                transcript.add(.note("Stopped by \(actor.nameAtEnd). It won’t come back to this by itself."), at: now())
                owner?.record(.stopped, "\(actor.name) stopped what \(agent.title) had planned for later", agent: agent.id, trigger: actor.triggerID)
            }
        }
        if endsAfterTurn { endProcess() }
    }

    /// Waits for a process that `stop` has asked to end, so that something else can take over the conversation.
    /// A turn that was open ends in its own time.
    func processEnds() async {
        guard !isTurnOpen, process != nil else { return }
        await listening?.wait(atMost: timing.stopPatience + .seconds(2))
    }

    /// The person said no to a start that asked first.
    func declineStart(by actor: Requester) {
        showStopped(by: actor, "Not started: \(actor.nameAtEnd) said no", deed: "chose not to start")
    }

    private func showStopped(by actor: Requester?, _ activity: String, deed: String = "stopped") {
        if case .person = actor { work.isHeld = true }
        work.queuedAt = nil
        work.openQuestion = nil
        work.answeredQuestion = nil
        givenYes = nil
        update {
            $0.state = .stopped
            $0.request = nil
            $0.activity = activity
            $0.limitedUntil = nil
        }
        save()
        owner?.record(.stopped, actor.map { "\($0.name) \(deed) \(agent.title)" } ?? "\(agent.title) stopped", agent: agent.id, trigger: actor?.triggerID)
        // Only what it was sent back for was stopped, not what it had asked before.
        if work.outbox.isEmpty { _ = askParkedQuestion() }
        owner?.agentPaused(self)
    }

    /// Ends the process without changing how the agent looks. The conversation can go on later.
    func endProcess() {
        idleTimer?.cancel()
        guard let process else { return }
        endsAfterTurn = true
        if backgroundTasks.isEmpty, !isTurnOpen {
            process.closeInput()
            Task { [timing] in
                try? await Task.sleep(for: timing.stopPatience)
                process.terminate()
            }
        } else {
            process.terminate()
        }
    }

    /// Ends everything at once and saves, for when Redcar quits.
    func quit() async {
        isQuitting = true
        idleTimer?.cancel()
        launching?.cancel()
        transcript.saveDrafts()
        save()
        process?.terminate()
        await listening?.value
        await endingLeftover?.value
        // A half-made worktree is taken back or finished, and remembered. Not for ever: git may be
        // waiting for a network that isn't there.
        await launching?.wait(atMost: .seconds(15))
        save()
        isClosed = true
    }

    // MARK: - Settings that can change in the middle

    func setPermissionMode(_ mode: PermissionMode) async throws {
        if process != nil {
            // The launch flag says "manual"; this request calls the same thing "default".
            _ = try await control("set_permission_mode", ["mode": .string(mode == .manual ? "default" : mode.rawValue)])
        }
        update(touching: false) { $0.permissionMode = mode }
    }

    func setModel(_ model: String?) async throws {
        if process != nil { _ = try await control("set_model", model.map { ["model": .string($0)] } ?? [:]) }
        update(touching: false) { $0.model = model }
    }

    func setEffort(_ effort: Effort?) async throws {
        if process != nil {
            if let effort {
                _ = try await control("apply_flag_settings", ["settings": ["effortLevel": .string(effort.rawValue)]])
            } else if isTurnOpen {
                // Only a new process goes back to the default.
                endsAfterTurn = true
            } else {
                endProcess()
            }
        }
        update(touching: false) { $0.effort = effort }
    }

    private func nextControlID() -> String {
        controlCount += 1
        return "redcar-\(controlCount)"
    }

    private func control(_ subtype: String, _ fields: [String: JSONValue]) async throws -> JSONValue {
        guard let process else { throw HostError("Claude Code isn’t running.") }
        let id = nextControlID()
        let timer = Task { [weak self, patience = timing.controlPatience] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self?.finishControl(id, .failure(HostError("Claude Code didn’t respond. Try again in a moment."))) }
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            controls[id] = continuation
            process.send(ClaudeInput.control(subtype, id: id, fields))
        }
    }

    private func finishControl(_ id: String, _ result: Swift.Result<JSONValue, any Error>) {
        controls.removeValue(forKey: id)?.resume(with: result)
    }

    // MARK: - What Claude Code reports

    private func receive(_ message: ClaudeMessage) {
        switch message {
        case .turnStarted(let session, let mode):
            if let session { update(touching: false) { $0.claudeSession = session } }
            if let mode { adopt(mode) }
            if !reportsSentMessages, let first = inFlight.first { pickedUp(first) }
            openTurn()
        case .sessionState(.running): openTurn()
        case .sessionState(.requiresAction): break
        case .sessionState(.idle):
            isIdle = true
            settleIfDone()
            settleWithoutResult()
        case .permissionMode(let mode): adopt(mode)
        case .progress(let text): showActivity(AgentWords.short(text, 120))
        case .thinking:
            openTurn()
            showActivity("Thinking")
        case .assistant(let message): receive(message)
        case .toolResults(let results, nil): results.forEach(finishTool)
        case .toolResults: break
        case .toolDenied(let id): finishTool(.init(toolUseID: id, text: "", isError: true, wasDenied: true))
        case .taskFinished(let id, let summary):
            if case .tool(let use)? = openTools[id]?.kind, ["Agent", "Task"].contains(use.name) { reports[id] = summary }
        case .textStarted(let key): startDraft(key)
        case .textDelta(let key, let text): extendDraft(key, with: text)
        case .toolRequest(let request):
            openTurn()
            defer { givenYes = nil }
            if let givenYes, stopping == nil, AgentWords.permission(for: request) == givenYes.permission {
                process?.send(ClaudeInput.allow(request, adding: givenYes.always ? AgentWords.alwaysRule(in: request) : nil))
                return
            }
            prompts.append(request)
            if stopping == nil { showNextRequest(otherwise: "Thinking") }
        case .requestCancelled(let id):
            prompts.removeAll { $0.id == id }
            if stopping == nil, agent.request?.id == id { showNextRequest(otherwise: "Thinking") }
        case .response(let response):
            finishControl(response.requestID, response.error.map { .failure(HostError("Claude Code said: \($0)")) } ?? .success(response.body))
        case .sentMessage(let id, let state):
            reportsSentMessages = true
            switch state {
            case .queued: break
            case .started, .completed:
                pickedUp(id)
                if state == .completed { settleIfDone() }
            case .cancelled:
                if stopping != nil { dropQueued([id]) }
                inFlight.removeAll { $0 == id }
                settleIfDone()
            }
        case .result(let result): receive(result)
        case .limit(let limit):
            self.limit = limit
            if !limit.isReached { update(touching: false) { $0.limitedUntil = nil } }
        case .retrying(let attempt, let most):
            // Once is nothing to worry anyone with.
            if attempt > 1 { showActivity("Can’t reach Claude, trying again (\(attempt) of \(most))") }
        case .backgroundTasks(let tasks): receive(tasks)
        case .compacted:
            contextTokens = nil
            transcript.add(.note("Claude summarized the conversation so far to make room."), at: now())
        case .ignored: break
        }
    }

    /// Something is going on, whether or not anyone asked: a finished background command, for
    /// example, makes Claude take a turn by itself.
    private func openTurn() {
        lastResult = nil
        isIdle = false
        idleTimer?.cancel()
        guard !isTurnOpen else { return }
        if !backgroundHasNews { checkBacks.claudeCameBack(now: now()) }
        beginTurn()
        // It was in the queue, and works now all the same, so it can have what it was to be told.
        if agent.state == .queued {
            work.queuedAt = nil
            flushOutbox()
        }
        // Nobody spoke to it, so what it asked stays open.
        if prompts.isEmpty, work.openQuestion == nil { setWorking("Thinking") }
    }

    private func beginTurn() {
        guard !isTurnOpen else { return }
        isTurnOpen = true
        backgroundHasNews = false
        turnNumber += 1
        lastText = ""
    }

    private func showActivity(_ text: String) {
        guard agent.state == .working, stopping == nil else { return }
        update { $0.activity = text }
    }

    private func adopt(_ mode: String) {
        let mode = mode == "default" ? PermissionMode.manual : PermissionMode(rawValue: mode)
        if let mode { update(touching: false) { $0.permissionMode = mode } }
    }

    private func receive(_ message: ClaudeMessage.Assistant) {
        openTurn()
        guard message.parent == nil else {
            // A subagent's work shows only as what is going on, not in the conversation.
            for case .toolUse(let call) in message.blocks {
                showActivity(AgentWords.activity(for: call.name, input: call.input, folder: agent.workingPath))
            }
            return
        }
        // The result repeats the error, and decides what it means.
        guard !message.isAPIError else { return }
        promptWasTaken()
        if let tokens = message.contextTokens {
            contextTokens = tokens
            contextModel = message.model ?? contextModel
            showContextUse()
        }
        for block in message.blocks {
            switch block {
            case .thinking: break
            case .text(let text): finishText(text, of: message.id)
            case .toolUse(let call): startTool(call)
            }
        }
    }

    /// Claude has the opening prompt now, so from here on there is a conversation to resume.
    private func promptWasTaken() {
        let unread = work.errands?.filter { errand in work.outbox.contains { $0.id == errand.message } }
        guard work.start != nil || unread != work.errands else { return }
        work.start = nil
        work.errands = unread?.isEmpty == true ? nil : unread
        save()
    }

    private func showContextUse() {
        guard let contextTokens, let contextWindow, contextWindow > 0 else { return }
        let used = min(contextTokens / contextWindow, 1)
        // To the nearest percent, so that it doesn't change with every message.
        update(touching: false) { $0.contextUsed = (used * 100).rounded() / 100 }
    }

    // MARK: Text

    private func startDraft(_ key: ClaudeMessage.DraftKey) {
        openTurn()
        drafts[key] = now()
        showActivity("Writing a reply")
    }

    private func extendDraft(_ key: ClaudeMessage.DraftKey, with text: String) {
        guard !text.isEmpty else { return }
        if drafts[key] == nil { startDraft(key) }
        transcript.extendDraft(key.itemID, from: drafts[key] ?? now(), with: text)
    }

    /// The finished block replaces its draft.
    private func finishText(_ text: String, of message: String) {
        let key = drafts.keys.filter { $0.message == message }.min { $0.index < $1.index }
        let began = key.flatMap { drafts.removeValue(forKey: $0) }
        guard !text.trimmed.isEmpty else {
            if let key { transcript.dropDraft(key.itemID) }
            return
        }
        lastText = text
        let id: String
        if let key {
            id = key.itemID
        } else {
            blockCounts[message, default: 0] += 1
            id = "\(message)-text-\(blockCounts[message, default: 0])"
        }
        transcript.put(TranscriptItem(id: id, date: began ?? now(), kind: .assistant(text: text)))
    }

    /// Whatever was streaming stays as far as it got.
    private func finishDrafts() {
        for (key, date) in drafts {
            if let text = transcript.draftText(key.itemID), text.trimmed.isEmpty {
                transcript.dropDraft(key.itemID)
            } else if let text = transcript.draftText(key.itemID) {
                transcript.put(TranscriptItem(id: key.itemID, date: date, kind: .assistant(text: text)))
            }
        }
        drafts = [:]
        blockCounts = [:]
    }

    // MARK: Tools

    private func startTool(_ call: ClaudeMessage.ToolCall) {
        showActivity(AgentWords.activity(for: call.name, input: call.input, folder: agent.workingPath))
        if call.name == "ExitPlanMode", let plan = call.input["plan"]?.string?.trimmed, !plan.isEmpty {
            // A plan is something to read, not a tool's output.
            transcript.put(TranscriptItem(id: "\(call.id)-plan", date: now(), kind: .assistant(text: plan)))
        }
        checkBacks.began(call)
        let detail = AgentWords.detail(for: call.name, input: call.input, folder: agent.workingPath)
        let item = TranscriptItem(id: call.id, date: now(), kind: .tool(.init(name: AgentWords.toolName(call.name), detail: detail, status: .running)))
        openTools[call.id] = item
        if call.name == "Bash", let command = call.input["command"]?.string, PullRequestAddress.isCreated(by: command) { makingPullRequest[call.id] = command }
        transcript.put(item)
    }

    private func finishTool(_ result: ClaudeMessage.ToolResult) {
        checkBacks.ended(result, now: now())
        guard var item = openTools.removeValue(forKey: result.toolUseID), case .tool(var use) = item.kind else { return }
        use.status = result.wasDenied ? .denied : result.isError ? .failed : .done
        // An error may say that there is one already, which is this agent's too.
        if let command = makingPullRequest.removeValue(forKey: result.toolUseID), !result.wasDenied, let made = PullRequestAddress.created(by: command, printing: result.text) {
            remember(pullRequest: made)
        }
        let output = reports.removeValue(forKey: result.toolUseID) ?? result.text
        use.output = output.isEmpty ? nil : AgentWords.trimmedOutput(output)
        item.kind = .tool(use)
        transcript.put(item)
    }

    private func finishOpenTools(as status: TranscriptItem.ToolUse.Status) {
        for var item in openTools.values {
            guard case .tool(var use) = item.kind else { continue }
            use.status = status
            item.kind = .tool(use)
            transcript.put(item)
        }
        openTools = [:]
    }

    private func receive(_ tasks: [ClaudeMessage.BackgroundTask]) {
        if tasks.count < backgroundTasks.count { backgroundHasNews = true }
        backgroundTasks = tasks
        guard tasks.isEmpty else { return }
        if isTurnOpen, lastResult != nil {
            // The last subagent is done. Claude normally takes a turn to say so; if it doesn't, stop waiting.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.settleIfDone()
            }
        } else if !isTurnOpen {
            scheduleIdleEnd()
        }
    }

    // MARK: - The end of a turn

    private func receive(_ result: ClaudeMessage.Result) {
        lastResult = result
        addCost(result)
        if let window = result.contextWindows.first(where: { name, _ in contextModel.map { name.hasPrefix($0) || $0.hasPrefix(name) } ?? false })?.value
            ?? result.contextWindows.values.max() {
            contextWindow = window
            showContextUse()
        }
        if let stopping, result.wasInterrupted || result.isError {
            dropQueued(stopping.dropped)
        }
        if !reportsSentMessages { inFlight.forEach(pickedUp) }
        if result.startupFailure == nil {
            promptWasTaken()
        } else {
            // It never got as far as reading anything.
            inFlight = []
        }
        if let stopping, !stopping.awaitsExit, !inFlight.isEmpty, stopping.dropped.isDisjoint(with: inFlight) {
            // What was to be stopped is over. What was said after that is a new turn.
            closeTurn(tools: .failed)
            showInterrupted(by: stopping.actor)
            work.isHeld = nil
            beginTurn()
            return setWorking("Thinking")
        }
        settleIfDone()
    }

    /// The running total starts again after a crash and carries over after a clean exit, so only
    /// this turn's own cost can be added up.
    private func addCost(_ result: ClaudeMessage.Result) {
        let turn: Double
        if let cost = result.turnCost {
            turn = cost
        } else if let total = result.totalCost {
            let before = max(reportedTotalCost, reportedTotalCost == 0 ? min(agent.costUSD ?? 0, total) : 0)
            turn = max(0, total - before)
            reportedTotalCost = total
        } else {
            return
        }
        if turn > 0 { update(touching: false) { $0.costUSD = ($0.costUSD ?? 0) + turn } }
    }

    /// A result ends the turn, unless more of our messages are waiting to be read, a question is still
    /// open, or subagents are at work in the background and will wake Claude when they are done.
    /// A command left running (a dev server, say) doesn't hold it up.
    private func settleIfDone() {
        guard isTurnOpen, let result = lastResult, inFlight.isEmpty, prompts.isEmpty, stopping?.awaitsExit != true else { return }
        if !result.isError, stopping == nil, let task = backgroundTasks.first(where: { $0.type != "local_bash" }) {
            return showActivity("Waiting for a subagent: \(AgentWords.short(task.description, 60))")
        }
        settle(result)
    }

    /// Some built-in commands end without a result. Don't show the agent as working for ever.
    private func settleWithoutResult() {
        guard isTurnOpen, lastResult == nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.isIdle, self.isTurnOpen, self.lastResult == nil, self.inFlight.isEmpty else { return }
            self.lastResult = .init(isError: false, errors: [], contextWindows: [:])
            self.settleIfDone()
        }
    }

    private func settle(_ result: ClaudeMessage.Result) {
        let stopping = stopping
        closeTurn(tools: result.isError ? .failed : .done)
        if result.isError || result.wasInterrupted {
            if stopping != nil || result.wasInterrupted {
                showInterrupted(by: stopping?.actor)
            } else if let limit, limit.isReached {
                showLimited(until: limit.resetsAt)
            } else {
                if result.conversationIsMissing {
                    // Whatever happens now, what it was sent back for is kept until someone else has it.
                    let errands = work.errands
                    dropQueued(Set(work.outbox.map(\.id)))
                    work.errands = errands
                    update { $0.claudeSession = nil }
                    if work.parkedQuestions != nil {
                        work.parkedQuestions = nil
                        note("What it asked before can’t be answered any more, because Claude Code no longer has this conversation.")
                    }
                }
                fail(AgentWords.failure(result))
                passOnErrands()
            }
        } else {
            finish(with: result.text?.trimmed.nonEmpty ?? lastText.trimmed)
        }
        if endsAfterTurn { endProcess() } else { scheduleIdleEnd() }
    }

    private func closeTurn(tools: TranscriptItem.ToolUse.Status) {
        isTurnOpen = false
        lastResult = nil
        givenYes = nil
        showCheckBacks()
        stopping?.timer?.cancel()
        stopping = nil
        finishDrafts()
        finishOpenTools(as: tools)
    }

    private func finish(with text: String) {
        if let question = ClosingQuestion.find(in: text) {
            update { $0.outcome = text }
            return ask(Agent.Request(kind: .message(question)))
        }
        if let question = work.openQuestion { return endAside(question) }
        let headline = AgentWords.headline(text)
        update {
            $0.state = .finished
            $0.request = nil
            $0.activity = headline.isEmpty ? "Finished without saying anything" : headline
            $0.outcome = text.isEmpty ? nil : text
            $0.isUnread = true
        }
        owner?.record(.finished, "\(agent.title) finished", agent: agent.id, trigger: nil)
        // It isn't at its end while something is to be answered.
        let asks = askParkedQuestion()
        owner?.agentPaused(self)
        if !asks { owner?.agentEnded(self, .finishes, text: text) }
    }

    /// The end of a turn nobody asked for, such as when a background command is done.
    private func endAside(_ question: Agent.Request) {
        if agent.request?.id != question.id { showAgain(question) }
        owner?.agentPaused(self)
    }

    private func fail(_ reason: String) {
        transcript.add(.problem(reason), at: now())
        if let question = work.openQuestion { return endAside(question) }
        update {
            $0.state = .failed
            $0.request = nil
            $0.activity = AgentWords.short(reason, 200)
            $0.outcome = reason
            $0.isUnread = true
        }
        owner?.record(.failed, "\(agent.title) failed: \(AgentWords.short(reason, 200))", agent: agent.id, trigger: nil)
        // Resume comes first if there is something Claude hasn't been told. Without a conversation nobody could be answered.
        let asks = agent.claudeSession != nil && work.outbox.isEmpty && askParkedQuestion()
        owner?.agentPaused(self)
        if !asks { owner?.agentEnded(self, .fails, text: reason) }
    }

    private func showInterrupted(by actor: Requester?) {
        let words = actor.map { "Stopped by \($0.nameAtEnd)" } ?? "Stopped"
        transcript.add(.note(words), at: now())
        showStopped(by: actor, words)
    }

    /// Not a failure: it can carry on, and nothing is lost.
    private func showLimited(until date: Date?) {
        let words = AgentWords.limited(until: date, now: now())
        if let question = work.openQuestion {
            transcript.add(.note(words), at: now())
            return endAside(question)
        }
        transcript.add(.note("\(words). Press Resume to carry on after that."), at: now())
        update {
            $0.state = .stopped
            $0.request = nil
            $0.activity = words
            $0.limitedUntil = date
            $0.isUnread = true
        }
        owner?.record(.stopped, "\(agent.title) stopped. \(words)", agent: agent.id, trigger: nil)
        owner?.agentPaused(self)
    }

    private func scheduleIdleEnd() {
        idleTimer?.cancel()
        guard process != nil, !isTurnOpen, backgroundTasks.isEmpty else { return }
        let scheduled = checkBacks.last.map { Duration.seconds(min(max($0.timeIntervalSince(now()), 0), 60 * 24 * 3600)) } ?? .zero
        idleTimer = Task { [weak self, limit = timing.idleLimit + scheduled] in
            // Time asleep doesn't count: what came due meanwhile happens after the Mac wakes.
            try? await Task.sleep(for: limit, clock: .suspending)
            guard !Task.isCancelled, let self, !self.isTurnOpen else { return }
            self.endProcess()
        }
    }

    private func showCheckBacks() {
        let isScheduled = process != nil && checkBacks.last.map { $0 > now() } == true
        update(touching: false) { $0.isScheduled = isScheduled ? true : nil }
    }

    private func processExited(_ exit: ClaudeProcess.Exit) {
        let wasEnding = endsAfterTurn
        let result = lastResult
        process = nil
        work.process = nil
        listening = nil
        idleTimer?.cancel()
        inFlight = []
        backgroundTasks = []
        checkBacks = CheckBacks()
        for id in Array(controls.keys) { finishControl(id, .failure(HostError("Claude Code quit before it could do that."))) }
        guard !isQuitting else { return }
        save()
        showCheckBacks()
        defer { owner?.processEnded(self) }

        guard isTurnOpen else { return }
        if let stopping {
            dropQueued(stopping.dropped)
            closeTurn(tools: .failed)
            showInterrupted(by: stopping.actor)
            if !work.outbox.isEmpty {
                // Said after Stop, so it still counts.
                work.isHeld = nil
                setWorking("Starting Claude Code")
                wake()
            }
        } else if !prompts.isEmpty {
            // The question outlives the process: it is answered with a message to a new one.
            prompts = []
            closeTurn(tools: .failed)
        } else if let result, result.isError || work.outbox.isEmpty {
            settle(result)
        } else if wasEnding, !work.outbox.isEmpty || work.start != nil {
            // It was already on its way out when something more was asked of it.
            wake()
        } else {
            closeTurn(tools: .failed)
            fail(AgentWords.exit(exit))
        }
    }
}

private extension ClaudeMessage.DraftKey {
    var itemID: String { "\(message)-\(index)" }
}

extension Agent.Request {
    /// What was asked with everything the decision depends on, for standing answers: "Should I run this?"
    /// means nothing without what comes before and after it. Nil for requests that must always go to a person.
    /// `message` is all that Claude said when it ended its turn with a question.
    func asked(in message: String? = nil) -> String? {
        switch kind {
        case .questions(let questions):
            questions.map { question in
                ([question.text] + question.options.map { "- \($0.label)" + ($0.detail.isEmpty ? "" : ": \($0.detail)") }).joined(separator: "\n")
            }.joined(separator: "\n\n")
        case .message(let text): (message ?? text).count > 6000 ? "…" + (message ?? text).suffix(6000) : message ?? text
        case .start, .place, .permission, .plan: nil
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}

private extension Agent.Request {
    /// A yes, a no or a choice, and not just the next message.
    var isAnsweredByChoice: Bool {
        switch kind {
        case .questions, .permission, .plan: true
        case .start, .place, .message: false
        }
    }
}
#endif
