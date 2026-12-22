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
        if unpushed.commits > 0 { parts.append(unpushed.commits == 1 ? "1 commit" : "\(unpushed.commits) commits") }
        if unpushed.stashes > 0 { parts.append(unpushed.stashes == 1 ? "1 stash" : "\(unpushed.stashes) stashes") }
        if unpushed.inside > 0 { parts.append("work in \(unpushed.inside == 1 ? "a repository" : "\(unpushed.inside) repositories") inside it") }
        return parts
    }

    /// The same for an agent's page. An agent without a folder of its own shares one, and what is in it may not be its work.
    static func onPage(_ agent: Agent) -> String? {
        guard let what = what(agent.unpushed) else { return nil }
        let place = agent.hasOwnWorktree || agent.unpushed?.isUnsure == true ? "" : " in \(agent.projectName)"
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
                Button(isCompact ? "Push…" : "Commit and Push…", action: ship)
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .fixedSize()
                    .accessibilityLabel("Commit and Push")
            }
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color.unpushedBar)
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
