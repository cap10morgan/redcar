import RedcarModel
import SwiftUI

/// Work that exists only on one Mac, in words.
enum UnpushedWords {
    static let title = "Not pushed"
    static func title(_ unpushed: Agent.Unpushed?) -> String {
        guard let unpushed, unpushed.isUnsure else { return title }
        return parts(unpushed).isEmpty ? "Maybe not pushed" : title
    }

    static let symbol = "arrow.up.circle.fill"

    /// "3 files not committed, 2 commits". Nil when everything is on a remote, or there is nothing git knows about.
    static func what(_ unpushed: Agent.Unpushed?) -> String? {
        guard let unpushed, !unpushed.isEmpty else { return nil }
        return (parts(unpushed) + (unpushed.isUnsure ? ["git can’t read this folder"] : [])).joined(separator: ", ")
    }

    private static func parts(_ unpushed: Agent.Unpushed) -> [String] {
        var parts: [String] = []
        if unpushed.files > 0 { parts.append("\(unpushed.files == 1 ? "1 file" : "\(unpushed.files) files") not committed") }
        if unpushed.commits > unpushed.away { parts.append(commits(unpushed.commits - unpushed.away)) }
        if unpushed.away > 0 { parts.append(commits(unpushed.away) + " on another branch") }
        if unpushed.stashes > 0 { parts.append(unpushed.stashes == 1 ? "1 stash" : "\(unpushed.stashes) stashes") }
        if unpushed.inside > 0 { parts.append("work in \(unpushed.inside == 1 ? "a repository" : "\(unpushed.inside) repositories") inside it") }
        return parts
    }

    private static func commits(_ count: Int) -> String { count == 1 ? "1 commit" : "\(count) commits" }

    /// What committing and pushing in the folder leaves behind, and what to do about each.
    static func leftBehind(_ unpushed: Agent.Unpushed?) -> [String] {
        guard let unpushed else { return [] }
        var left: [String] = []
        if unpushed.away > 0 { left.append("\(commits(unpushed.away)) on another branch. Check that branch out to push \(unpushed.away == 1 ? "it" : "them").") }
        if unpushed.stashes > 0 { left.append(unpushed.stashes == 1 ? "1 stash. Git can’t push it until it is applied and committed." : "\(unpushed.stashes) stashes. Git can’t push them until they are applied and committed.") }
        if unpushed.inside > 0 { left.append("Work in \(unpushed.inside == 1 ? "a repository" : "\(unpushed.inside) repositories") inside this folder. Each has to be pushed by itself.") }
        return left
    }

    /// The same for an agent's page. An agent without a folder of its own shares one, and what is in it may not be its work.
    static func onPage(_ agent: Agent) -> String? {
        guard let what = what(agent.unpushed) else { return nil }
        let place = agent.hasOwnWorktree || agent.unpushed?.isUnsure == true ? "" : " in \(agent.place?.name ?? "its folder")"
        return what + place + (agent.unpushed?.hasRemote == false ? ". This project has no remote to push to." : "")
    }
}

/// Across the top of an agent's page for as long as its folder has work that is on no remote.
struct UnpushedBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let agent: Agent
    let isCompact: Bool
    let ship: () -> Void

    var body: some View {
        if let what = UnpushedWords.onPage(agent) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Label {
                    Text("\(Text(UnpushedWords.title(agent.unpushed)).fontWeight(.semibold))  \(what)")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } icon: {
                    Image(systemName: UnpushedWords.symbol)
                }
                .accessibilityElement(children: .combine)
                let canBeSent = agent.unpushed?.canBeSent == true
                Button(!canBeSent ? "Details…" : isCompact ? "Push…" : "Commit and Push…", action: ship)
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .fixedSize()
                    .accessibilityLabel(canBeSent ? "Commit and Push" : "Details of what isn’t pushed")
            }
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            // Not further down: beside a tall card nothing is left between this and the bottom of the page.
            .background(Color.unpushedBar, ignoresSafeAreaEdges: .horizontal)
        }
    }
}

/// The same in a list.
struct UnpushedLabel: View {
    @Environment(\.backgroundProminence) private var prominence
    let agent: Agent

    var body: some View {
        if let what = UnpushedWords.what(agent.unpushed) {
            // Not a label, whose icon gets a wide column of its own in lists on iOS.
            Text("\(Image(systemName: UnpushedWords.symbol)) \(Text(UnpushedWords.title(agent.unpushed)).fontWeight(.semibold)): \(what)")
                .font(.footnote)
                .foregroundStyle(prominence == .increased ? .white : .unpushed)
        }
    }
}
