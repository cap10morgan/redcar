import Foundation

/// A pretend Mac with made-up work, for previews, screenshots and `--demo`.
/// It answers commands plausibly but never starts anything real.
public actor DemoHost: HostClient {
    private var state: HostState
    private var transcripts: [Agent.ID: [TranscriptItem]]
    private var listeners: [UUID: AsyncStream<HostUpdate>.Continuation] = [:]

    public init(state: HostState = DemoHost.sampleState(), transcripts: [Agent.ID: [TranscriptItem]] = DemoHost.sampleTranscripts) {
        self.state = state
        self.transcripts = transcripts
    }

    /// A Mac on its first launch: nothing running, nothing signed in, and so not even the morning summary on.
    public static func empty() -> DemoHost {
        DemoHost(state: HostState(
            host: HostInfo(id: UUID(), name: "Mac Studio", appVersion: "1.0"),
            triggers: StarterTriggers.make().map { starter in
                var trigger = starter
                trigger.isOn = false
                return TriggerStatus(trigger: trigger)
            },
            services: [
                ServiceStatus(service: .claude, condition: .needsSetup("Install Claude Code, then check again."), remedy: .install),
                ServiceStatus(service: .github, condition: .needsSetup("Run “gh auth login” in Terminal.")),
                ServiceStatus(service: .jira, condition: .needsSetup("Sign in with your Jira site, email and an API token.")),
            ]
        ), transcripts: [:])
    }

    public func updates() -> AsyncStream<HostUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: HostUpdate.self)
        continuation.yield(.state(state))
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.drop(id) } }
        return stream
    }

    private func drop(_ id: UUID) { listeners[id] = nil }

    private func send(_ update: HostUpdate) {
        state.apply(update)
        for listener in listeners.values { listener.yield(update) }
    }

    public func perform(_ command: HostCommand) async throws -> HostResult {
        switch command {
        case .startAgent(let title, let plan, _):
            guard let place = Place(plan.projectPath) else { throw HostError("Choose a project first.") }
            let agent = Agent(title: title ?? String(plan.prompt.prefix(60)), reason: .person(device: nil), state: .queued, activity: "Starting", projectPath: plan.projectPath, model: plan.model, permissionMode: plan.permissionMode)
            transcripts[agent.id] = [TranscriptItem(kind: .user(text: plan.prompt, answeredBy: nil, imageCount: 0))]
            send(.agent(agent))
            try work(agent.id, in: place)
            return .agent(agent.id)
        case .startOver(let id, let place):
            let old = try agent(id)
            guard old.projectReason != nil else { throw HostError("This agent can’t be started over in another project. Start a new agent instead.") }
            guard place != old.place else { throw HostError("It already works in \(place.name). Choose another project.") }
            let new = Agent(title: old.title, reason: old.reason, state: .queued, activity: "Starting", projectPath: place.text, projectReason: "You chose it.", model: old.model, effort: old.effort, permissionMode: old.permissionMode)
            transcripts[new.id] = (transcripts[id] ?? []).filter { if case .user = $0.kind { true } else { false } }.prefix(1).map { TranscriptItem(kind: $0.kind) }
            try change(id) { $0.request = nil; $0.state = .stopped; $0.activity = "Stopped by you"; $0.projectReason = nil }
            append(id, .note("Started over in \(place.name)"))
            send(.agent(new))
            try work(new.id, in: place)
            return .agent(new.id)
        case .reply(let id, .text(let text, _), nil) where try agent(id).isBusy:
            // Nobody reads it in the demo, so it can be taken back for as long as one likes.
            try change(id) { $0.queuedMessages.append(text) }
            return .done
        case .reply(let id, .start(let place), _):
            if case .place(let question)? = try agent(id).request?.kind { append(id, .user(text: question.prompt, answeredBy: nil, imageCount: 0)) }
            try change(id) { $0.projectReason = "You chose it." }
            try work(id, in: place)
            return .done
        case .reply(let id, .allow, _) where try agent(id).isAskingWhere: throw HostError("Choose a project first.")
        case .reply(let id, .deny, _) where try agent(id).isAskingWhere:
            try change(id) { $0.request = nil; $0.state = .stopped; $0.activity = "Not started: you said no" }
            return .done
        case .reply(let id, let reply, _):
            try change(id) { $0.request = nil; $0.state = .working; $0.activity = "Thinking" }
            append(id, .user(text: Self.words(reply), answeredBy: nil, imageCount: 0))
            return .done
        case .interrupt(let id), .stop(let id):
            try change(id) { $0.request = nil; $0.state = .stopped; $0.activity = "Stopped by you" }
            return .done
        case .resume(let id) where try agent(id).place == nil:
            try change(id) { $0.request = .init(kind: .place(Self.placeQuestion)); $0.state = .waiting; $0.activity = "Which project should this be in?" }
            return .done
        case .resume(let id):
            try change(id) { $0.state = .working; $0.activity = "Picking up where it left off" }
            return .done
        case .retitle(let id, let title): try change(id) { $0.title = title }; return .done
        case .setPermissionMode(let id, let mode): try change(id) { $0.permissionMode = mode }; return .done
        case .setModel(let id, let model): try change(id) { $0.model = model }; return .done
        case .setEffort(let id, let effort): try change(id) { $0.effort = effort }; return .done
        case .unqueueMessage(let id, let text): try change(id) { $0.queuedMessages.removeAll { $0 == text } }; return .message(text, images: [])
        case .loadShipPlan(let id):
            let agent = try agent(id)
            return .shipPlan(ShipPlan(branch: agent.branch ?? "main", base: "main", remote: "git@example.com:sam/corner-shop.git", uncommittedFiles: Array(Self.sampleChanges.files.map(\.path).prefix(agent.unpushed?.files ?? 0)), unpushedCommits: Array(repeating: "Apply gift cards before the total", count: agent.unpushed?.commits ?? 0), suggestedMessage: "Take gift cards off the cart total", suggestedTitle: agent.title, suggestedBody: "Gift cards now come off the subtotal, and the total can’t go below zero.", pullRequest: agent.pullRequest))
        case .commit(let id, _): try change(id) { $0.unpushed = .init(files: 0, commits: ($0.unpushed?.commits ?? 0) + 1) }; return .done
        case .push(let id): try change(id) { $0.unpushed?.commits = 0 }; return .done
        case .openPullRequest(let id, _, _, let draft):
            try change(id) { $0.pullRequest = .init(number: 214, url: URL(string: "https://example.com/corner-shop/pull/214")!, state: draft ? .draft : .open, checks: .running, review: .none) }
            return .done
        case .searchFiles(_, let query):
            let files = ["Sources/Cart/CartTotal.swift", "Sources/Cart/CartStore.swift", "Tests/CartTests/GiftCardTests.swift", "README.md"]
            return .files(query.isEmpty ? files : files.filter { $0.localizedCaseInsensitiveContains(query) })
        case .listSlashCommands: return .slashCommands([.init(name: "review", detail: "Review the current changes"), .init(name: "init", detail: "Write a CLAUDE.md for this project")])
        case .markRead(let id): try change(id) { $0.isUnread = false }; return .done
        case .remove(let id, _): send(.agentRemoved(id)); return .done
        case .openTranscript(let id): return .transcript(transcripts[id] ?? [])
        case .loadTranscriptPart(let id, _, _):
            let entries = (transcripts[id] ?? []).enumerated().map { TranscriptPart.Entry(place: $0, item: $1) }
            // It counts anew each time, so whoever asks gets everything.
            return .transcriptPart(TranscriptPart(entries: entries, mark: .init(run: UUID(), revision: 1), rest: 0))
        case .closeTranscript: return .done
        case .loadChanges: return .changes(Self.sampleChanges)
        case .draftTrigger(let text, let revising):
            try await Task.sleep(for: .seconds(1))
            if var trigger = revising {
                trigger.name += " (changed)"
                return .draft(TriggerDraft(trigger: trigger, notes: ["Changed as you asked: \(text)"]))
            }
            return .draft(TriggerDraft(trigger: Self.trigger(for: text), notes: ["This is the demo, so Claude wasn’t asked. It only shows what a trigger looks like."]))
        case .draftStandingAnswer(let id, let answer):
            let agent = try agent(id)
            var from: Trigger.ID?
            if case .trigger(let trigger, _, _, _) = agent.reason { from = trigger }
            return .draft(TriggerDraft(trigger: Trigger(name: "After a review, post the top findings", isOn: true, when: .agent(.init(moment: .asks, about: "what to do next after reviewing a pull request", example: agent.request?.summary, fromTrigger: from)), then: .reply(text: answer))))
        case .previewTrigger(let trigger):
            if case .schedule(let schedule) = trigger.when { return .preview(TriggerPreview(nextRun: schedule.next(after: .now))) }
            var matches: [TriggerPreview.Match] = [
                .init(id: "1", title: "Cart total ignores gift cards", url: URL(string: "https://example.com/1")),
                .init(id: "2", title: "Print prices with two decimals", url: URL(string: "https://example.com/2")),
            ]
            if case .startAgent(let plan) = trigger.then, let place = Place(plan.projectPath) {
                for i in matches.indices { matches[i].place = place }
            } else if case .github = trigger.when {
                matches[0].place = .folder(Self.shop)
                matches[1].place = .repository("acme/label-printer")
                if case .startAgent(let plan) = trigger.then, plan.tellsAuthor { matches[0].author = state.agents.first { $0.pullRequest != nil }?.title }
            }
            return .preview(TriggerPreview(matches: matches))
        case .saveTrigger(let trigger):
            var status = state.triggers.first { $0.id == trigger.id } ?? TriggerStatus(trigger: trigger)
            status.trigger = trigger
            send(.trigger(status))
            return .done
        case .deleteTrigger(let id): send(.triggerRemoved(id)); return .done
        case .checkTriggerNow(let id):
            if var status = state.triggers.first(where: { $0.id == id }) { status.lastChecked = .now; send(.trigger(status)) }
            return .done
        case .writeSummaryNow:
            if var summary = state.summaries.first { summary.id = UUID(); summary.date = .now; send(.summary(summary)) }
            return .done
        case .addProject(let path): send(.projects(state.projects + [Project(path: path, isGitRepository: true)])); return .done
        case .saveProject(let project): send(.projects(state.projects.map { $0.path == project.path ? project : $0 })); return .done
        case .loadFolders: return .folders(["/Users/sam/code/recipes"].filter { path in !state.projects.contains { $0.path == path } })
        case .loadRepositories:
            try await Task.sleep(for: .milliseconds(400))
            return .repositories(Self.sampleRepositories.filter { repository in !state.projects.contains { $0.path == Self.clone(of: repository.name) } })
        case .removeProject(let path): send(.projects(state.projects.filter { $0.path != path })); return .done
        case .saveSettings(let settings): send(.settings(settings)); return .done
        case .refreshServices, .signInToJira, .signOutOfJira: return .done
        }
    }

    private func agent(_ id: Agent.ID) throws -> Agent {
        guard let agent = state.agents.first(where: { $0.id == id }) else { throw HostError("That agent is gone.") }
        return agent
    }

    private func change(_ id: Agent.ID, _ body: (inout Agent) -> Void) throws {
        var agent = try agent(id)
        body(&agent)
        agent.updatedAt = .now
        send(.agent(agent))
    }

    /// At once in a folder, and after a moment in a repository, as if it had to be cloned.
    private func work(_ id: Agent.ID, in place: Place) throws {
        var folder = place.text
        if case .repository(let name) = place {
            folder = Self.clone(of: name)
            if !state.projects.contains(where: { $0.path == folder }) {
                try change(id) { $0.request = nil; $0.state = .queued; $0.activity = "Cloning \(name)"; $0.projectPath = name; $0.workingPath = name }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    try? finishCloning(name, for: id)
                }
                return
            }
        }
        try change(id) { $0.request = nil; $0.state = .working; $0.activity = "Reading the project"; $0.projectPath = folder; $0.workingPath = folder }
    }

    private func finishCloning(_ name: String, for id: Agent.ID) throws {
        // Stopped or removed meanwhile.
        guard try agent(id).state == .queued else { return }
        let folder = Self.clone(of: name)
        if !state.projects.contains(where: { $0.path == folder }) {
            send(.projects(state.projects + [Project(path: folder, isGitRepository: true)]))
            send(.activity(Activity(kind: .cloned, text: "Cloned \(name) into ~/code/\((folder as NSString).lastPathComponent)", agentID: id)))
        }
        try work(id, in: .folder(folder))
    }

    private static func clone(of repository: String) -> String { "/Users/sam/code/" + (repository as NSString).lastPathComponent }

    private func append(_ id: Agent.ID, _ kind: TranscriptItem.Kind) {
        let item = TranscriptItem(kind: kind)
        transcripts[id, default: []].append(item)
        send(.transcript(id, [item]))
    }

    /// The sample that is nearest to what was asked for.
    private static func trigger(for text: String) -> Trigger {
        func has(_ words: String...) -> Bool { words.contains { text.localizedCaseInsensitiveContains($0) } }
        if has("an agent", "the agent", "agents") {
            return Trigger(name: "After a review, post the top findings", when: .agent(.init(moment: .asks, about: "what to do next after reviewing a pull request")), then: .reply(text: "Post the six most important findings as concise questions."))
        }
        if has("jira", "ticket", "issue") {
            return Trigger(name: "Implement tickets assigned to me", when: .jira(query: "assignee = currentUser() AND status = \"In Progress\""), then: .startAgent(AgentPlan(prompt: "Implement {{key}}: {{title}}\n{{url}}\n\n{{details}}", projectPath: "")))
        }
        if has("every", "morning", "o’clock", "o'clock") {
            return Trigger(name: "Tidy up every morning", when: .schedule(.init(hour: 9, minute: 0)), then: .startAgent(AgentPlan(prompt: "Look for files nothing uses any more and list them.", projectPath: "")))
        }
        if has("review") {
            return Trigger(name: "Review pull requests that ask for me", when: .github(query: "is:pr is:open review-requested:@me"), then: .startAgent(AgentPlan(prompt: "Review {{url}}. Don’t post anything. Ask me what to do with the findings.", projectPath: "", permissionMode: .plan)))
        }
        return Trigger(name: "Look into failed checks", when: .github(query: "is:pr is:open author:@me status:failure"), then: .startAgent(AgentPlan(prompt: "Checks failed on {{title}} ({{url}}). Find out why and suggest a fix.", projectPath: "", goesToAuthor: true)))
    }

    private static func words(_ reply: Reply) -> String {
        switch reply {
        case .text(let text, _): text
        case .answers(let answers): answers.values.map { $0.joined(separator: ", ") }.joined(separator: "\n")
        case .allow: "Yes"
        case .start(let place): "Work in \(place.name)"
        case .allowAlways: "Yes, always"
        case .deny(let reason): reason ?? "No"
        }
    }
}

private extension Trigger.Schedule {
    func next(after date: Date) -> Date? {
        weekdays.compactMap { Calendar.current.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: $0), matchingPolicy: .nextTime) }.min()
    }
}

// MARK: - Sample data

extension DemoHost {
    static let shop = "/Users/sam/code/corner-shop"
    static let site = "/Users/sam/code/shop-website"

    public static let reviewAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    public static let permissionAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
    public static let ticketAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A3")!
    public static let finishedAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A4")!
    public static let searchAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A6")!
    public static let placeAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A7")!
    static let failedAgent = UUID(uuidString: "00000000-0000-0000-0000-0000000000A5")!
    static let ticketTrigger = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
    static let reviewTrigger = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!
    static let answerTrigger = UUID(uuidString: "00000000-0000-0000-0000-0000000000B3")!
    static let checksTrigger = UUID(uuidString: "00000000-0000-0000-0000-0000000000B4")!
    static let summaryTrigger = UUID(uuidString: "00000000-0000-0000-0000-0000000000B5")!

    public static func sampleState(now: Date = .now) -> HostState {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let review = "Review pull requests that ask for me"
        let ticket = "Implement tickets assigned to me"
        let pull = URL(string: "https://example.com/corner-shop/pull/212")!
        let issue = URL(string: "https://example.com/browse/SHOP-148")!
        return HostState(
            host: HostInfo(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!, name: "Mac Studio", appVersion: "1.0"),
            agents: [
                Agent(id: reviewAgent, title: "Review: Save carts between visits", reason: .trigger(id: reviewTrigger, name: review, event: "Priya asked for your review on #212", url: pull), state: .waiting, activity: "Finished reviewing. What should I do with the findings?",
                      request: .init(id: "demo-question", kind: .questions([.init(text: "I found 9 things in this pull request. What should I do with them?", header: "Findings", options: [.init(label: "Post the most important", detail: "The top 6, as concise questions"), .init(label: "Post all of them", detail: "As one review with comments"), .init(label: "Keep them here", detail: "Don’t post anything yet")])])),
                      projectPath: shop, createdAt: ago(18), updatedAt: ago(2), costUSD: 0.84),
                Agent(id: permissionAgent, title: "Update the payment library", reason: .person(device: "Sam’s iPhone"), state: .waiting, activity: "Wants to run a command",
                      request: .init(id: "demo-permission", kind: .permission(.init(tool: "Bash", detail: "npm install payments@5.2.0 --save-exact", alwaysRule: "Bash(npm install *)"))),
                      projectPath: site, workingPath: site + "-update-payments", branch: "redcar/update-payments", createdAt: ago(9), updatedAt: ago(1), costUSD: 0.21, changes: .init(files: 2, added: 14, removed: 9), unpushed: .init(files: 2, commits: 0)),
                Agent(id: ticketAgent, title: "SHOP-148 Cart total ignores gift cards", reason: .trigger(id: ticketTrigger, name: ticket, event: "SHOP-148 moved to In Progress", url: issue), state: .working, activity: "Running the checkout tests",
                      projectPath: shop, workingPath: shop + "-shop-148", branch: "redcar/shop-148", createdAt: ago(31), updatedAt: ago(0.2), costUSD: 1.37, changes: .init(files: 5, added: 122, removed: 38), unpushed: .init(files: 2, commits: 1)),
                Agent(id: placeAgent, title: "SHOP-153 Print gift receipts", reason: .trigger(id: ticketTrigger, name: ticket, event: "SHOP-153 moved to In Progress", url: issue), state: .waiting, activity: "Which project should this be in?",
                      request: .init(id: "demo-place", kind: .place(placeQuestion)), projectPath: "", createdAt: ago(13), updatedAt: ago(12)),
                Agent(id: searchAgent, title: "SHOP-151 Speed up product search", reason: .trigger(id: ticketTrigger, name: ticket, event: "SHOP-151 moved to In Progress", url: issue), state: .working, activity: "Reading Search/ProductIndex.swift",
                      projectPath: shop, projectReason: "The ticket is about the product search, which is part of the shop.", workingPath: shop + "-shop-151", branch: "redcar/shop-151", createdAt: ago(6), updatedAt: ago(0.1), costUSD: 0.12, unpushed: .init(files: 0, commits: 0)),
                Agent(id: finishedAgent, title: "Explain the nightly import", reason: .person(device: nil), state: .finished, activity: "Wrote a one-page explanation", outcome: "The import runs at 2:00 and retries three times.", projectPath: shop, createdAt: ago(140), updatedAt: ago(122), isUnread: true, costUSD: 0.33),
                Agent(id: failedAgent, title: "Review: Bump the linter", reason: .trigger(id: reviewTrigger, name: review, event: "Alex asked for your review on #209", url: pull), state: .failed, activity: "Claude Code lost its connection", outcome: "Claude Code lost its connection.", projectPath: site, createdAt: ago(300), updatedAt: ago(290), costUSD: 0.05),
            ],
            triggers: [
                TriggerStatus(trigger: Trigger(id: ticketTrigger, name: ticket, isOn: true, when: .jira(query: "assignee = currentUser() AND status = \"In Progress\""), then: .startAgent(AgentPlan(prompt: "Implement {{key}}: {{title}}\n{{url}}\n\n{{details}}", projectPath: ""))), lastChecked: ago(0.5), nextCheck: now.addingTimeInterval(30), lastFired: ago(6), matchCount: 2),
                TriggerStatus(trigger: Trigger(id: reviewTrigger, name: review, isOn: true, when: .github(query: "is:pr is:open review-requested:@me"), then: .startAgent(AgentPlan(prompt: "Review {{url}}. Don’t post anything. Ask me what to do with the findings.", projectPath: "", permissionMode: .plan, usesWorktree: false))), lastChecked: ago(0.7), nextCheck: now.addingTimeInterval(20), lastFired: ago(18), matchCount: 1),
                TriggerStatus(trigger: Trigger(id: answerTrigger, name: "Run the tests after a fix", isOn: true, when: .agent(.init(moment: .asks, about: "whether to run the tests again after a fix", fromTrigger: ticketTrigger)), then: .reply(text: "Yes, always run the tests after a fix.")), lastFired: ago(25)),
                TriggerStatus(trigger: Trigger(id: checksTrigger, name: "Tell me when my checks fail", isOn: false, when: .github(query: "is:pr is:open author:@me status:failure"), then: .notify(text: "Checks failed on {{title}}"))),
                TriggerStatus(trigger: Trigger(id: summaryTrigger, name: "Morning summary", isOn: true, when: .schedule(.init(hour: 8, minute: 30)), then: .morningSummary), nextCheck: Trigger.Schedule(hour: 8, minute: 30).next(after: now), lastFired: ago(200)),
            ],
            recent: [
                Activity(date: ago(2), kind: .asked, text: "Review: Save carts between visits is waiting for you", agentID: reviewAgent),
                Activity(date: ago(6), kind: .fired, text: "SHOP-151 moved to In Progress", triggerID: ticketTrigger),
                Activity(date: ago(25), kind: .answeredAutomatically, text: "Answered SHOP-148 for you: run the tests after a fix", agentID: ticketAgent, triggerID: answerTrigger),
                Activity(date: ago(122), kind: .finished, text: "Explain the nightly import finished", agentID: finishedAgent),
                Activity(date: ago(200), kind: .summary, text: "Morning summary is ready"),
                Activity(date: ago(301), kind: .cloned, text: "Cloned acme/shop-website into ~/code/shop-website", agentID: failedAgent),
            ],
            services: [
                ServiceStatus(service: .claude, condition: .ready(account: "2.1"), location: "/opt/homebrew/bin/claude"),
                ServiceStatus(service: .github, condition: .ready(account: "sam")),
                ServiceStatus(service: .jira, condition: .ready(account: "sam@example.com")),
            ],
            projects: [Project(path: shop, isGitRepository: true, lastUsed: ago(6)), Project(path: site, isGitRepository: true, lastUsed: ago(9))],
            summaries: [MorningSummary(
                id: UUID(uuidString: "00000000-0000-0000-0000-0000000000D1")!, date: ago(200), since: ago(200 + 24 * 60), state: .ready,
                headline: "Gift cards are nearly done, and one review is blocking Priya.",
                yesterday: [.init(text: "Merged the new address form (#207)", url: pull), .init(text: "Moved SHOP-140 to Done", url: issue)],
                today: [.init(text: "Finish SHOP-148, gift cards in the cart total", url: issue, agentID: ticketAgent), .init(text: "Start SHOP-151, product search", url: issue)],
                blockers: [.init(text: "SHOP-133 is waiting on the bank’s test account", url: issue)],
                needsYou: [.init(text: "Priya’s pull request #212 has waited a day for your review", url: pull, agentID: reviewAgent)]
            )],
            settings: HostSettings(allowsDevices: true)
        )
    }

    private static let placeQuestion = Agent.PlaceQuestion(
        prompt: "Implement SHOP-153: Print gift receipts\nhttps://example.com/browse/SHOP-153\n\nA gift receipt shows what was bought, but no prices.",
        why: "Redcar isn’t sure which project this belongs in. The ticket doesn’t say whether the receipt is made by the shop or by the label printer.",
        suggestions: [.init(.folder(shop), detail: "You chose it for SHOP-148"), .init(.repository("acme/label-printer"), detail: "Prints receipts and price tags")]
    )

    public static let sampleRepositories = [
        Repository(name: "acme/label-printer", about: "Prints receipts and price tags"),
        Repository(name: "acme/shop-app", about: "The shop on iPhone"),
        Repository(name: "acme/warehouse", about: "Stock, deliveries and returns"),
        Repository(name: "acme/brand", about: "Logos, colors and photos"),
    ]

    public static let sampleTranscripts: [Agent.ID: [TranscriptItem]] = [
        reviewAgent: [
            .init(id: "1", kind: .user(text: "Review https://example.com/corner-shop/pull/212. Don’t post anything. Ask me what to do with the findings.", answeredBy: "Review pull requests that ask for me", imageCount: 0)),
            .init(id: "2", kind: .tool(.init(name: "Bash", detail: "gh pr diff 212", status: .done, output: "14 files changed"))),
            .init(id: "3", kind: .tool(.init(name: "Read", detail: "Cart/CartStore.swift", status: .done))),
            .init(id: "4", kind: .assistant(text: "I read all 14 files. The approach is sound. The **most important** problem: a saved cart keeps its old prices, so a customer could check out below cost.\n\n1. `CartStore.restore()` never refreshes prices.\n2. Two tabs can overwrite each other’s cart.\n3. Carts are never cleaned up.")),
        ],
        permissionAgent: [
            .init(id: "1", kind: .user(text: "Move us to version 5 of the payment library.", answeredBy: nil, imageCount: 0)),
            .init(id: "2", kind: .assistant(text: "Version 5 renames two calls we use. I’ve updated both. Next I need to install it.")),
        ],
        ticketAgent: [
            .init(id: "1", kind: .user(text: "Implement SHOP-148: Cart total ignores gift cards", answeredBy: "Implement tickets assigned to me", imageCount: 0)),
            .init(id: "2", kind: .assistant(text: "The total is worked out before gift cards are applied. I’ll move that step and add tests.")),
            .init(id: "3", kind: .tool(.init(name: "Edit", detail: "Cart/CartTotal.swift", status: .done, output: "Updated 2 places"))),
            .init(id: "4", kind: .user(text: "Yes, always run the tests after a fix.", answeredBy: "Run the tests after a fix", imageCount: 0)),
            .init(id: "5", kind: .tool(.init(name: "Bash", detail: "swift test --filter Checkout", status: .running))),
        ],
        searchAgent: [
            .init(id: "1", kind: .note("Redcar chose corner-shop: The ticket is about the product search, which is part of the shop.")),
            .init(id: "2", kind: .user(text: "Implement SHOP-151: Speed up product search", answeredBy: "Implement tickets assigned to me", imageCount: 0)),
            .init(id: "3", kind: .tool(.init(name: "Read", detail: "Search/ProductIndex.swift", status: .running))),
        ],
    ]

    public static let sampleChanges = Changes(base: "main", files: [
        .init(path: "Sources/Cart/CartTotal.swift", status: .modified, added: 6, removed: 3, diff: """
        @@ -12,9 +12,12 @@ struct CartTotal {
             let items: [CartItem]
             let giftCards: [GiftCard]
         
        -    var amount: Decimal {
        -        items.reduce(0) { $0 + $1.price }
        -    }
        +    var amount: Decimal {
        +        let subtotal = items.reduce(0) { $0 + $1.price }
        +        let credit = giftCards.reduce(0) { $0 + $1.balance }
        +        return max(0, subtotal - credit)
        +    }
        """),
        .init(path: "Tests/CartTests/GiftCardTests.swift", status: .added, added: 3, removed: 0, diff: """
        @@ -0,0 +1,3 @@
        +@Test func giftCardsReduceTheTotal() {
        +    #expect(CartTotal(items: [.mug], giftCards: [.ten]).amount == 2)
        +}
        """),
    ])
}

private extension Agent {
    var isAskingWhere: Bool { if case .place = request?.kind { true } else { false } }

    /// In the middle of something, or waiting for a yes or no that a message isn't.
    var isBusy: Bool {
        switch request?.kind {
        case .permission, .plan, .start, .place: true
        case .questions, .message: false
        case nil: state == .working
        }
    }
}
