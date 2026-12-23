import RedcarModel
import SwiftUI

extension HostModel {
    /// Until there is something for Redcar to do, Overview shows how to begin.
    /// Never in place of an agent: it may be waiting for an answer.
    var needsGettingStarted: Bool {
        guard connection == .connected, state.agents.isEmpty else { return false }
        return !state.hasOwnTrigger
    }

    fileprivate var claudeStatus: ServiceStatus? { state.services.first { $0.service == .claude } }
    fileprivate var claude: ServiceStatus.Condition { claudeStatus?.condition ?? .checking }
}

extension HostState {
    /// The morning summary is on from the start, so it doesn't count.
    var hasOwnTrigger: Bool { triggers.contains { $0.trigger.isOn && $0.trigger.then != .morningSummary } }
}

/// First launch: the two things to do before Redcar is useful, and which are done.
struct GettingStarted: View {
    @Environment(AppModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.openURL) private var openURL
    let host: HostModel

    var body: some View {
        let hasClaude = if case .ready = host.claude { true } else { false }

        Section {
            Step(number: 1, title: "Claude Code", detail: claudeDetail, isDone: hasClaude) {
                switch host.claudeStatus?.remedy {
                case .install: Button("How to Install") { URL(string: "https://code.claude.com/docs/en/setup").map { openURL($0) } }
                case .choosePath:
                    #if os(macOS)
                    if host.isLocal { SettingsButton("Choose Its Location…", tab: .claude) }
                    #endif
                case nil: EmptyView()
                }
                if case .checking = host.claude {} else if !hasClaude {
                    Button("Check Again") { host.run(.refreshServices) }
                }
            }
            Step(number: 2, title: "Describe your first trigger", detail: "In plain words, such as “When a pull request asks for my review, review it and ask me what to do.”", isDone: host.state.hasOwnTrigger) {
                if hasClaude {
                    Button("New Agent…") { model.isStartingAgent = true }
                    Button("Describe a Trigger") { model.screen = .triggers }.primaryButton()
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Let’s get Redcar going")
                    .font(.title.weight(.semibold))
                    .fontDesign(.serif)
                    .foregroundStyle(Color.primary)
                    .accessibilityAddTraits(.isHeader)
                Text("Redcar watches for work, starts Claude Code agents to do it, and shows you what they need.")
                    .font(.body.weight(.regular))
                    .foregroundStyle(Color.secondary)
            }
            .textCase(nil)
            .padding(.bottom, 8)
        }

        Section {
            ForEach(host.state.services.filter { $0.service != .claude }) { status in
                LabeledContent {
                    serviceButton(status)
                } label: {
                    Text(OverviewWords.name(status.service))
                    Text(detail(status))
                }
            }
            LabeledContent {
                #if os(macOS)
                if host.isLocal { Button("Add a Folder…") { shell.isAddingProject = true } }
                #endif
            } label: {
                Text("Projects")
                Text(host.state.projects.isEmpty ? "None added" : host.state.projects.map(\.name).formatted(.list(type: .and)))
            }
        } header: {
            Text("If you use them")
        } footer: {
            Text("Triggers can watch GitHub and Jira for new work. Redcar finds the project for it and clones it if need be. Adding yours helps it choose.")
        }
    }

    private var claudeDetail: String {
        switch host.claude {
        case .checking: "Looking for it…"
        case .ready(let version): "Found version \(version) on \(host.state.host.name)."
        case .needsSetup(let what), .problem(let what): what
        }
    }

    private func detail(_ status: ServiceStatus) -> String {
        switch status.condition {
        case .checking: "Checking…"
        case .ready(let account): "Signed in as \(account)"
        case .needsSetup(let what), .problem(let what): what
        }
    }

    @ViewBuilder private func serviceButton(_ status: ServiceStatus) -> some View {
        if OverviewWords.problem(status) != nil {
            #if os(macOS)
            if status.service == .jira, host.isLocal {
                SettingsButton("Sign In…", tab: .jira)
            } else {
                Button("Check Again") { host.run(.refreshServices) }
            }
            #else
            Button("Check Again") { host.run(.refreshServices) }
            #endif
        }
    }
}

private struct Step<Actions: View>: View {
    let number: Int
    let title: String
    let detail: String
    let isDone: Bool
    @ViewBuilder let actions: Actions

    var body: some View {
        IconRow {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                HStack { actions.padding(.top, 4) }
            }
        } icon: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "\(number).circle")
                .foregroundStyle(isDone ? AnyShapeStyle(Color.signalGreen) : AnyShapeStyle(.secondary))
                .accessibilityLabel(isDone ? "Done" : "Step \(number)")
        }
        .buttonStyle(.bordered)
    }
}
