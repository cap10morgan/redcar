import RedcarModel
import SwiftUI

/// What a trigger would do if it were turned on now, in words.
struct DryRun: View {
    let host: HostModel
    let trigger: Trigger
    let title: String
    @State private var result: Result<TriggerPreview, any Error>?
    @State private var isChecking = false
    @State private var runs = 0
    /// A script is only ever run when the person asks, and never by itself after an edit.
    @State private var approvedScript: Trigger.Condition?

    private struct Key: Hashable {
        var when: Trigger.Condition
        /// Only then is it said where each would work.
        var findsProject: Bool
        var tellsAuthor: Bool
        var runs: Int
    }

    var body: some View {
        Section(title) {
            content
        }
        .task(id: Key(when: trigger.when, findsProject: trigger.findsProject, tellsAuthor: trigger.tellsAuthor, runs: runs)) { await check() }
    }

    @ViewBuilder private var content: some View {
        if case .agent(let condition) = trigger.when {
            switch condition.moment {
            case .asks: Text("It fires the next time an agent asks. Questions already waiting for you stay yours. \(Trigger.asksYouFirst)")
            case .finishes: Text("It fires the next time an agent finishes. Agents that already finished don’t count.")
            case .fails: Text("It fires the next time an agent fails. Agents that already failed don’t count.")
            }
        } else if case .command(let script, _) = trigger.when, !trigger.missingSearch, !host.state.runs(script, for: trigger.id) {
            Text("Redcar runs this script only once you turn the trigger on, so read it first.")
        } else if needsAsking, result == nil, !isChecking {
            LabeledContent("Run the script once to see what it finds. Nothing will fire.") {
                Button("Run Script", action: runScript)
                    .disabled(trigger.missingSearch)
            }
        } else if trigger.missingSearch {
            Text("Finish “When” to see what matches.").foregroundStyle(.secondary)
        } else if isChecking || result == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(needsAsking ? "Running the script…" : "Looking for matches…").foregroundStyle(.secondary)
            }
        } else {
            switch result {
            case .success(let preview): show(preview)
            case .failure(let error): problem(error.localizedDescription)
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder private func show(_ preview: TriggerPreview) -> some View {
        if let text = preview.problem {
            problem(text)
        } else if case .schedule = trigger.when {
            if let next = preview.nextRun {
                Text("It next runs \(TimeWords.soon(next)).")
            } else {
                Text("It has no next time. Choose at least one day.")
            }
        } else if preview.matches.isEmpty {
            Text("Nothing matches now. It fires when something starts to match.")
        } else {
            let count = preview.matches.count
            Text(count == 1 ? "1 thing matches now, and won’t fire. It fires when something new matches." : "\(count) things match now, and won’t fire. It fires when something new matches.")
            ForEach(preview.matches.prefix(5)) { match in
                VStack(alignment: .leading, spacing: 2) {
                    if let url = match.url {
                        Link(destination: url) { Text(match.title).frame(maxWidth: .infinity, alignment: .leading) }
                            .foregroundStyle(.primary)
                            .accessibilityHint("Opens in your browser")
                    } else {
                        Text(match.title)
                    }
                    if let author = match.author {
                        Text("Would go to “\(author)”").font(.callout).foregroundStyle(.secondary)
                    } else if let place = PlaceWords.place(of: match, for: trigger) {
                        Text(place).font(.callout).foregroundStyle(.secondary)
                    }
                    if let note = match.note, match.author == nil {
                        Label(note, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if count > 5 { Text("And \(count - 5) more").foregroundStyle(.secondary) }
        }
        if needsAsking { Button("Run Again", action: runScript) }
    }

    private func problem(_ text: String) -> some View {
        LabeledContent {
            Button("Try Again") { if needsAsking { runScript() } else { runs += 1 } }
        } label: {
            ProblemLabel(text)
        }
    }

    private func runScript() {
        approvedScript = trigger.when
        runs += 1
    }

    private var needsAsking: Bool {
        if case .command = trigger.when { true } else { false }
    }

    private func check() async {
        result = nil
        isChecking = false
        if case .agent = trigger.when { return }
        if trigger.missingSearch || (needsAsking && approvedScript != trigger.when) { return }
        // Wait for a pause in typing.
        if !needsAsking { try? await Task.sleep(for: .milliseconds(600)) }
        guard !Task.isCancelled else { return }
        approvedScript = nil
        isChecking = true
        do {
            let answer = try await host.perform(.previewTrigger(trigger))
            guard !Task.isCancelled else { return }
            if case .preview(let preview) = answer { result = .success(preview) }
        } catch {
            guard !Task.isCancelled else { return }
            result = .failure(error)
        }
        isChecking = false
    }
}

extension HostState {
    /// Whether a script is one that a person has read and turned on. The Mac runs no other, not even to try it.
    func runs(_ script: String, for id: Trigger.ID) -> Bool {
        guard let trigger = triggers.first(where: { $0.id == id })?.trigger, trigger.isOn, case .command(script, _) = trigger.when else { return false }
        return true
    }
}

private extension Trigger {
    var tellsAuthor: Bool { if case .startAgent(let plan) = then { plan.tellsAuthor } else { false } }
    var findsProject: Bool { if case .startAgent(let plan) = then { plan.projectPath.isEmpty } else { false } }

    /// There is nothing to try yet.
    var missingSearch: Bool {
        switch when {
        case .jira(let query), .github(let query): query.withoutPadding.isEmpty
        case .command(let script, _): script.withoutPadding.isEmpty
        case .schedule(let schedule): schedule.weekdays.isEmpty
        case .agent: false
        }
    }
}
