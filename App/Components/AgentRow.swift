import RedcarModel
import SwiftUI

/// One agent in a list: what it's doing, why it exists and where.
struct AgentRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.backgroundProminence) private var prominence
    let host: HostModel
    let agent: Agent
    /// Off where the agent's question is shown right below.
    var showsActivity = true

    var body: some View {
        IconRow {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(agent.title)
                        .fontWeight(agent.isUnread || agent.state == .waiting ? .semibold : .medium)
                        .lineLimit(lineLimit)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    if agent.isUnread { UnreadDot() }
                    if !typeSize.isAccessibilitySize { age }
                }
                if showsActivity {
                    Text(AgentRowWords.activity(agent)).font(.callout).lineLimit(lineLimit)
                }
                Text(whyAndWhere)
                    .font(.footnote)
                    .foregroundStyle(quiet)
                    .lineLimit(lineLimit)
                if agent.comesBack {
                    Label(AgentRowWords.comesBack, systemImage: AgentRowWords.comesBackSymbol)
                        .labelStyle(.titleAndIcon)
                        .font(.footnote)
                        .foregroundStyle(quiet)
                }
                UnpushedLabel(agent: agent)
                if let pull = agent.pullRequest {
                    Label(AgentRowWords.pullRequest(pull), systemImage: AgentRowWords.pullRequestSymbol(pull))
                        .labelStyle(.titleAndIcon)
                        .font(.footnote)
                        .foregroundStyle(quiet)
                }
                if typeSize.isAccessibilitySize { age }
            }
        } icon: {
            StateIcon(state: agent.state)
        }
        // Not combined: VoiceOver takes the checkmark of a finished agent to mean that its row is selected.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var age: some View { AgeText(date: agent.updatedAt).font(.footnote).foregroundStyle(quiet) }
    private var lineLimit: Int? { typeSize.isAccessibilitySize ? nil : 2 }
    /// Secondary text is too faint on a selected row's red.
    private var quiet: AnyShapeStyle { prominence == .increased ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary) }

    private var whyAndWhere: String {
        "\(AgentWords.reason(agent.reason)) · \(AgentRowWords.place(agent, hostLabel: model.hostLabel(host)))"
    }

    private var spoken: String {
        [agent.title, agent.state.title, agent.isUnread ? "Unread" : nil, AgentRowWords.activity(agent), agent.comesBack ? AgentRowWords.comesBack : nil, AgentWords.reason(agent.reason),
         AgentRowWords.place(agent, hostLabel: model.hostLabel(host)), UnpushedWords.what(agent.unpushed).map { "\(UnpushedWords.title(agent.unpushed)): \($0)" }, agent.pullRequest.map { "Pull request " + AgentRowWords.pullRequest($0) },
         TimeWords.ago(agent.updatedAt)]
            .compactMap(\.self).joined(separator: ", ")
    }
}

/// An icon beside text that may run to several lines, level with the first one. Above it when the text needs the width.
struct IconRow<Content: View, Icon: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth = 22
    @ViewBuilder let content: Content
    @ViewBuilder let icon: Icon

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            icon.frame(width: iconWidth)
            content
        }
    }
}

/// The icon half of a state. Always next to the state's name, in the row or its section header.
struct StateIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.backgroundProminence) private var prominence
    let state: Agent.State

    var body: some View {
        Image(systemName: state.symbol)
            // On a selected row the background is already red.
            .foregroundStyle(prominence == .increased ? .white : state.color)
            .symbolEffect(.rotate.byLayer, options: .repeat(.continuous).speed(0.3), isActive: state == .working && !reduceMotion)
            .accessibilityLabel(state.title)
    }
}

private struct UnreadDot: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Circle().fill(prominence == .increased ? .white : .carRed).frame(width: 7, height: 7)
    }
}

/// Everything that can be done to an agent from outside its conversation. Used in row menus,
/// the menu bar's Agent menu and swipe actions.
struct AgentActions: View {
    @Environment(ShellModel.self) private var shell
    @Environment(\.openURL) private var openURL
    let host: HostModel
    let agent: Agent

    var body: some View {
        if agent.canStop {
            Button("Stop", systemImage: "stop.circle") { host.run(.stop(agent.id)) }
        }
        if agent.canResume {
            Button("Resume", systemImage: "play.circle") { host.run(.resume(agent.id)) }
        }
        if agent.isUnread {
            Button("Mark as Read", systemImage: "envelope.open") { host.run(.markRead(agent.id)) }
        }
        if let pull = agent.pullRequest {
            Button("Open Pull Request", systemImage: "arrow.triangle.pull") { openURL(pull.url) }
        }
        Divider()
        Button("Remove…", systemImage: "trash", role: .destructive) { shell.removing = .init(host: host.id, agent: agent.id) }
    }
}

extension Agent {
    var canStop: Bool { state == .waiting || state == .working || state == .queued || isScheduled == true }
    /// Claude has arranged to carry on later. Not worth saying while it is working anyway.
    var comesBack: Bool { isScheduled == true && state != .working }
    var canResume: Bool { state == .stopped || state == .failed }
    var hasOwnWorktree: Bool { workingPath != projectPath }
    var isAskingToStart: Bool { if case .start = request?.kind { true } else { false } }
    /// Its last turn is over and nothing is waiting for an answer that only Redcar could give.
    var canContinueElsewhere: Bool { claudeSession != nil && (state == .finished || canResume) }
}

/// Asks before an agent is removed, and what to do with its worktree.
struct RemoveAgentDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(ShellModel.self) private var shell

    func body(content: Content) -> some View {
        let removing = shell.removing.flatMap(model.resolve)
        content.confirmationDialog(
            removing.map { "Remove “\($0.agent.title)”?" } ?? "",
            isPresented: Binding { removing != nil } set: { if !$0 { shell.removing = nil } },
            titleVisibility: .visible,
            presenting: removing
        ) { host, agent in
            if agent.hasOwnWorktree {
                Button("Remove and Keep Worktree") { remove(agent, on: host, deletingWorktree: false) }
                Button("Remove and Delete Worktree", role: .destructive) { remove(agent, on: host, deletingWorktree: true) }
            } else {
                Button("Remove", role: .destructive) { remove(agent, on: host, deletingWorktree: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _, agent in
            Text(message(agent))
        }
    }

    private func message(_ agent: Agent) -> String {
        var stops = agent.canStop ? "It will be stopped. " : ""
        if let what = UnpushedWords.what(agent.unpushed), agent.hasOwnWorktree { stops = "\(UnpushedWords.title(agent.unpushed)): \(what). " + stops }
        guard agent.hasOwnWorktree else { return stops + "Its conversation goes away. Files it changed stay as they are." }
        return stops + "Its conversation goes away. Its worktree is \((agent.workingPath as NSString).lastPathComponent). A worktree with uncommitted or unpushed work is never deleted."
    }

    private func remove(_ agent: Agent, on host: HostModel, deletingWorktree: Bool) {
        Task {
            guard await host.remove(agent.id, deletingWorktree: deletingWorktree) else { return }
            if model.selectedAgent?.agent == agent.id { model.selectedAgent = nil }
        }
    }
}
