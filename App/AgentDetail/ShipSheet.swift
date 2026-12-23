import RedcarModel
import SwiftUI

/// Commit, push and open a pull request: three separate steps, each saying what it does before it does it.
struct ShipSheet: View {
    let host: HostModel
    let agent: Agent

    enum Step {
        case commit, push, pullRequest
        var title: String {
            switch self {
            case .commit: "Commit"
            case .push: "Push"
            case .pullRequest: "Pull request"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var plan: ShipPlan?
    @State private var loadProblem: String?
    @State private var message = ""
    @State private var title = ""
    @State private var details = ""
    @State private var isDraft = true
    @State private var running: Step?
    /// The connection went, and nobody knows yet whether the step was carried out.
    @State private var isUnsure = false
    @State private var work: Task<Void, Never>?
    @State private var problem: (step: Step, text: String)?

    var body: some View {
        NavigationStack {
            Group {
                if let plan {
                    if let problem = plan.problem {
                        ContentUnavailableView("Can’t commit or push", systemImage: "arrow.triangle.branch", description: Text(problem))
                    } else {
                        Form {
                            leftBehindSection
                            commitSection(plan)
                            pushSection(plan)
                            pullRequestSection(plan)
                        }
                        .formStyle(.grouped)
                    }
                } else if let loadProblem {
                    ContentUnavailableView {
                        Label("Couldn’t look at the project", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadProblem)
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                } else {
                    ProgressView("Looking at the project…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Commit and Push")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(running != nil && !isUnsure).tint(.carRedFill) }
            }
        }
        #if os(macOS)
        .frame(width: 580, height: 640)
        #endif
        .interactiveDismissDisabled(running != nil && !isUnsure)
        .onDisappear { work?.cancel() }
        .task { await load() }
    }

    // MARK: Steps

    /// First, so nobody takes a finished push for everything being pushed.
    @ViewBuilder private var leftBehindSection: some View {
        let left = UnpushedWords.leftBehind(agent.unpushed)
        if !left.isEmpty {
            Section {
                ForEach(left, id: \.self) { text in
                    Label { Text(text) } icon: { Image(systemName: UnpushedWords.symbol).foregroundStyle(Color.unpushed) }
                }
            } header: {
                Text("Not pushed by the steps below")
            } footer: {
                Text("You can ask the agent to do it.")
            }
        }
    }

    private func commitSection(_ plan: ShipPlan) -> some View {
        Section {
            if plan.uncommittedFiles.isEmpty {
                Done("Everything is committed")
            } else {
                if host.isLocal {
                    Text("Saves \(files(plan.uncommittedFiles.count)) to \(name(plan.branch)). Nothing leaves this Mac yet.")
                } else {
                    Text("Saves \(files(plan.uncommittedFiles.count)) to \(name(plan.branch)) on \(host.state.host.name). Nothing leaves that Mac yet.")
                }
                DisclosureGroup(files(plan.uncommittedFiles.count)) {
                    ForEach(plan.uncommittedFiles, id: \.self) { file in
                        Text(file).font(.callout.monospaced()).lineLimit(1).truncationMode(.head).help(file)
                    }
                }
                Field("Message", text: $message, lines: 2...8)
                StepButton("Commit \(files(plan.uncommittedFiles.count))", running: "Committing…", step: .commit, current: running, isReady: !message.isBlank) {
                    perform(.commit, .commit(agent.id, message: message))
                }
            }
            failure(of: .commit)
        } header: {
            Text(Step.commit.title)
        }
    }

    private func pushSection(_ plan: ShipPlan) -> some View {
        Section {
            if let remote = plan.remote {
                if plan.unpushedCommits.isEmpty {
                    if plan.uncommittedFiles.isEmpty { Done("Everything on \(plan.branch) is pushed") } else { Text("Nothing to push until you commit").foregroundStyle(.secondary) }
                } else {
                    Text("Sends \(commits(plan.unpushedCommits.count)) to \(name(plan.branch)) at \(name(remote)).")
                    ForEach(Array(plan.unpushedCommits.enumerated()), id: \.offset) { _, subject in
                        Label(subject, systemImage: "smallcircle.filled.circle").font(.callout).foregroundStyle(.secondary)
                    }
                    if !plan.uncommittedFiles.isEmpty {
                        Text("Changes you haven’t committed stay behind.").font(.callout).foregroundStyle(.secondary)
                    }
                    StepButton("Push \(commits(plan.unpushedCommits.count))", running: "Pushing…", step: .push, current: running) {
                        perform(.push, .push(agent.id))
                    }
                }
            } else {
                Text("This project has nowhere to push to. Add a remote called origin first.").foregroundStyle(.secondary)
            }
            failure(of: .push)
        } header: {
            Text(Step.push.title)
        }
    }

    @ViewBuilder private func pullRequestSection(_ plan: ShipPlan) -> some View {
        Section {
            let pull = Self.pullRequest(of: agent, in: plan)
            if let pull {
                Link(destination: pull.url) { PullRequestLabel(pull: pull) }
                Text(pull.isOver ? "It’s over, so later work needs a new pull request." : "Anything you push to \(name(plan.branch)) is added to it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let pull, !pull.isOver {
                EmptyView()
            } else if plan.remote == nil {
                Text("Needs somewhere to push to.").foregroundStyle(.secondary)
            } else if plan.branch == plan.base {
                Text("This agent works on \(name(plan.base)) itself, so there is nothing to compare.").foregroundStyle(.secondary)
            } else {
                Text("Asks to merge \(name(plan.branch)) into \(name(plan.base)). Everyone who can see the project can see it.")
                Field("Title", text: $title, lines: 1...3)
                Field("Description", text: $details, lines: 4...14)
                Toggle("Draft", isOn: $isDraft)
                if !plan.unpushedCommits.isEmpty {
                    Text("Push first, so the pull request has your commits.").font(.callout).foregroundStyle(.secondary)
                }
                StepButton(isDraft ? "Create Draft Pull Request" : "Create Pull Request", running: "Creating…", step: .pullRequest, current: running, isReady: !title.isBlank && plan.unpushedCommits.isEmpty) {
                    perform(.pullRequest, .openPullRequest(agent.id, title: title, body: details, draft: isDraft))
                }
            }
            failure(of: .pullRequest)
        } header: {
            Text(Step.pullRequest.title)
        }
    }

    @ViewBuilder private func failure(of step: Step) -> some View {
        if isUnsure, running == step {
            Label("\(Unconfirmed.title). Redcar asks \(host.state.host.name) as soon as it is back.", systemImage: "questionmark.circle")
        } else if let problem, problem.step == step {
            Label(problem.text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    // MARK: Work

    private func load() async {
        loadProblem = nil
        do {
            guard case .shipPlan(let new) = try await host.perform(.loadShipPlan(agent.id)) else { return }
            // Keep anything the person has written.
            if message == plan?.suggestedMessage ?? "" { message = new.suggestedMessage }
            if title == plan?.suggestedTitle ?? "" { title = new.suggestedTitle }
            if details == plan?.suggestedBody ?? "" { details = new.suggestedBody }
            plan = new
        } catch is CancellationError {
        } catch {
            if plan == nil { loadProblem = error.localizedDescription }
        }
    }

    private func perform(_ step: Step, _ command: HostCommand) {
        guard running == nil else { return }
        running = step
        problem = nil
        work = Task {
            do {
                // In a task of its own, or git would be ended halfway when the page goes away and this with it.
                _ = try await Task { try await host.perform(command) { isUnsure = true } }.value
                await load()
            } catch is UnconfirmedError {
                // By now it is back, so what the steps show says what became of this one.
                problem = (step, "The connection was lost, and nobody can tell what became of this. Go by what is shown here now.")
                if Task.isCancelled { host.reportDoubt("The connection was lost during “\(step.title)” for “\(agent.title)”. Look at it again under Commit and Push.") }
                await load()
            } catch {
                problem = (step, error.localizedDescription)
                // Someone who has closed this would never hear of it.
                if Task.isCancelled { host.problem = "“\(step.title)” didn’t work for “\(agent.title)”. \(error.localizedDescription)" }
                // It may have failed because things are no longer as shown.
                await load()
            }
            isUnsure = false
            running = nil
        }
    }

    /// The one that is still open, or else the last. The plan has just been asked for; the agent's own is
    /// from its last turn, unless it was opened since.
    static func pullRequest(of agent: Agent, in plan: ShipPlan) -> Agent.PullRequest? {
        guard let planned = plan.pullRequest else { return agent.pullRequest }
        if let own = agent.pullRequest, own.number > planned.number { return own }
        return planned
    }

    // MARK: Words

    private func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }
    private func commits(_ count: Int) -> String { count == 1 ? "1 commit" : "\(count) commits" }
    private func name(_ text: String) -> Text { Text(text).fontWeight(.medium) }
}

private struct Done: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label { Text(text) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.signalGreen) }
    }
}

private struct Field: View {
    let title: String
    @Binding var text: String
    let lines: ClosedRange<Int>

    init(_ title: String, text: Binding<String>, lines: ClosedRange<Int>) {
        self.title = title
        _text = text
        self.lines = lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: $text, axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .lineLimit(lines)
        }
    }
}

private struct StepButton: View {
    let title: String
    let runningTitle: String
    let step: ShipSheet.Step
    let current: ShipSheet.Step?
    var isReady = true
    let action: () -> Void

    init(_ title: String, running: String, step: ShipSheet.Step, current: ShipSheet.Step?, isReady: Bool = true, action: @escaping () -> Void) {
        self.title = title
        runningTitle = running
        self.step = step
        self.current = current
        self.isReady = isReady
        self.action = action
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(current == step ? runningTitle : title, action: action)
                .primaryButton()
                .disabled(!isReady || current != nil)
            if current == step { ProgressView().controlSize(.small) }
        }
    }
}

private extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

extension Agent.PullRequest {
    var isOver: Bool { state == .merged || state == .closed }
}
