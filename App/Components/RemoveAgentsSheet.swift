import RedcarModel
import SwiftUI

/// Several agents someone wants to remove at once.
enum Removal: Hashable, Identifiable {
    /// Those that have been over for a while, chosen by age.
    case finished
    case chosen(Set<AppModel.AgentRef>)

    var id: Self { self }

    /// How long ago an agent last did something.
    enum Age: Int, CaseIterable, Identifiable {
        case any = 0, day = 1, week = 7, month = 30
        var id: Self { self }

        var title: String {
            switch self {
            case .any: "Any time"
            case .day: "More than a day ago"
            case .week: "More than a week ago"
            case .month: "More than a month ago"
            }
        }

        func covers(_ agent: Agent, now: Date) -> Bool { now.timeIntervalSince(agent.updatedAt) >= Double(rawValue) * 24 * 60 * 60 }
    }
}

/// Which of several agents can go, and why the others stay.
struct RemovalPlan {
    /// What keeps an agent from being removed together with others.
    enum Obstacle: CaseIterable {
        case notOver, scheduled, unpushed, unknown, away

        init?(_ agent: Agent) {
            if agent.state != .finished && agent.state != .stopped { self = .notOver }
            else if agent.isScheduled == true { self = .scheduled }
            else if agent.hasUnpushedWork { self = .unpushed }
            // A worktree is always git's, so not knowing isn't the same as nothing.
            else if agent.hasOwnWorktree && agent.unpushed == nil { self = .unknown }
            else { return nil }
        }

        func words(_ count: Int) -> String {
            let isOne = count == 1
            return switch self {
            case .notOver: "\(count) \(isOne ? "isn’t" : "aren’t") finished or stopped"
            case .scheduled: "Claude may come back to \(count) by itself"
            case .unpushed: "\(count) \(isOne ? "has" : "have") work that isn’t pushed"
            case .unknown: "\(count) may have work that isn’t pushed"
            case .away: "\(count) \(isOne ? "is" : "are") on a Mac that isn’t connected"
            }
        }
    }

    var going: [AgentGroups.Item] = []
    var kept: [Obstacle: Int] = [:]

    @MainActor
    init(_ removal: Removal, age: Removal.Age, in model: AppModel, now: Date = .now) {
        let wanted: [AgentGroups.Item] = switch removal {
        // Failed ones are over too, so it is said that they stay.
        case .finished: [Agent.State.finished, .stopped, .failed].flatMap(model.agents).filter { age.covers($0.agent, now: now) }
        case .chosen(let refs): refs.compactMap(model.resolve)
        }
        for item in wanted {
            if let obstacle = item.host.connection == .connected ? Obstacle(item.agent) : .away { kept[obstacle, default: 0] += 1 } else { going.append(item) }
        }
    }

    /// Why some are kept, a line for each reason.
    var reasons: [String] { Obstacle.allCases.compactMap { obstacle in kept[obstacle].map(obstacle.words) } }

    /// What goes away, files included.
    func summary(deletingWorktrees: Bool) -> String {
        let count = going.count, unread = going.count(where: \.agent.isUnread), worktrees = deletingWorktrees ? going.count(where: \.agent.hasOwnWorktree) : 0
        guard count > 0 else { return "There is nothing to remove." }
        let what = count == 1 ? "1 agent goes away with its conversation." : "\(count) agents go away with their conversations."
        let files = switch worktrees {
        case 0: "Files they changed stay as they are."
        case 1: "1 worktree folder is deleted, with files in it that git ignores."
        default: "\(worktrees) worktree folders are deleted, with files in them that git ignores."
        }
        return what + (unread == 0 ? "" : unread == 1 ? " You haven’t looked at 1 yet." : " You haven’t looked at \(unread) yet.") + " " + files
            + (worktrees > 0 && worktrees < count ? " Files of agents without a worktree stay as they are." : "")
    }
}

/// Says what would go and what stays before it removes anything.
struct RemoveAgentsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.dismiss) private var dismiss
    let removal: Removal
    @State private var age = Removal.Age.week
    @State private var deletesWorktrees = false
    @State private var isRemoving = false

    var body: some View {
        let plan = RemovalPlan(removal, age: age, in: model)
        NavigationStack {
            Form {
                Section {
                    if removal == .finished {
                        Picker("Last active", selection: $age) { ForEach(Removal.Age.allCases) { Text($0.title).tag($0) } }
                    }
                    if plan.going.contains(where: \.agent.hasOwnWorktree) {
                        Toggle(isOn: $deletesWorktrees) {
                            Text("Delete their worktrees")
                            Text("A worktree with uncommitted or unpushed work is never deleted.")
                        }
                    }
                } footer: {
                    Text(plan.summary(deletingWorktrees: deletesWorktrees)).frame(maxWidth: .infinity, alignment: .leading)
                }
                if !plan.reasons.isEmpty {
                    Section(plan.kept.values.reduce(0, +) == 1 ? "1 is kept" : "\(plan.kept.values.reduce(0, +)) are kept") {
                        ForEach(plan.reasons, id: \.self) { Text($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isRemoving)
            .navigationTitle(removal == .finished ? "Remove Finished Agents" : "Remove Agents")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isRemoving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRemoving ? "Removing…" : "Remove \(plan.going.count)", role: .destructive) { remove(plan.going) }
                        .tint(.carRedFill)
                        .disabled(plan.going.isEmpty || isRemoving)
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 360)
        #endif
        .interactiveDismissDisabled(isRemoving)
    }

    private func remove(_ agents: [AgentGroups.Item]) {
        isRemoving = true
        Task {
            for (host, items) in Dictionary(grouping: agents, by: \.host.id) {
                guard let host = model.host(host) else { continue }
                let gone = await host.remove(items.map(\.agent.id), deletingWorktrees: deletesWorktrees)
                if let open = model.selectedAgent, open.host == host.id, gone.contains(open.agent) { model.selectedAgent = nil }
            }
            shell.severalAgents = []
            dismiss()
        }
    }
}
