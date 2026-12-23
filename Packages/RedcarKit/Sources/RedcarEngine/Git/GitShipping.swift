#if os(macOS)
import Foundation
import RedcarModel

extension GitWorker {
    public func shipPlan(for agent: Agent) async throws -> ShipPlan {
        guard FileManager.default.fileExists(atPath: agent.workingPath) else { return ShipPlan(problem: "This folder no longer exists") }
        guard let top = try await git(agent.workingPath).topLevel() else { return ShipPlan(problem: "Not a git repository") }
        let git = git(top)
        let status = try await git.status()
        let base = await git.base()
        var plan = try await facts(of: git)
        guard !plan.branch.isEmpty else {
            plan.problem = "No branch is checked out here"
            return plan
        }
        let branch = plan.branch
        if status.contains(where: \.isConflict) { plan.problem = "There are merge conflicts to resolve first" }

        var subjects: [String] = []
        if plan.head != nil {
            await git.learnRemoteBranch(branch)
            let pushed = await git.existing(["refs/remotes/origin/" + branch])
            plan.unpushedCommits = try await git.subjects(on: "HEAD", notOn: pushed + (base.map { [$0.ref] } ?? []))
            // A branch of its own with nothing to compare with: the first push of a new repository.
            if plan.remote != nil, pushed.isEmpty, base?.name == branch { plan.unpushedCommits = try await git.subjects(on: "HEAD", notOn: []) }
            if let base { subjects = try await git.subjects(on: "HEAD", notOn: [base.ref]) }
        }
        let title = Self.title(for: agent, branch: branch)
        plan.suggestedMessage = title
        plan.suggestedTitle = subjects.count == 1 && status.isEmpty ? subjects[0] : title
        plan.suggestedBody = Self.body(for: agent, subjects: subjects, template: Self.pullRequestTemplate(in: top))
        plan.pullRequest = await pullRequests(project: top, branches: [branch], includingEarlier: agent.pullRequest != nil)[branch] ?? agent.pullRequest
        return plan
    }

    /// What a commit, a push or a pull request takes for granted.
    func facts(of git: Git) async throws -> ShipPlan {
        try await ShipPlan(branch: git.currentBranch() ?? "", base: git.base()?.name ?? "", remote: git.shownRemote(), uncommittedFiles: git.status().map(\.path), head: git.commit("HEAD"))
    }

    /// An agent may have gone on working since the person looked. They said yes to what they saw.
    func check(_ plan: ShipPlan, in git: Git, _ parts: (ShipPlan) -> [String?]) async throws {
        guard parts(plan) == parts(try await facts(of: git)) else {
            throw HostError("Something changed here after you looked, so nothing was done. Have a look at how things are now, then try again.")
        }
    }

    /// The agent's title, led by the ticket it works on when the branch is named after one.
    static func title(for agent: Agent, branch: String) -> String {
        let title = agent.title.firstLine(limit: 120)
        guard case .trigger(_, _, let event, _) = agent.reason,
              let key = event.prefixMatch(of: /[A-Z][A-Z0-9]+-[0-9]+\b/).map({ String($0.output) }),
              branch.lowercased().contains(key.lowercased()),
              !title.localizedCaseInsensitiveContains(key) else { return title }
        return "\(key): \(title)"
    }

    static func body(for agent: Agent, subjects: [String], template: String?) -> String {
        var summary = withoutTalkOfShipping(agent.outcome ?? "")
        if summary.isEmpty { summary = subjects.reversed().map { "- \($0)" }.joined(separator: "\n") }
        if case .trigger(_, _, _, let url?) = agent.reason, !summary.contains(url.absoluteString) {
            summary += (summary.isEmpty ? "" : "\n\n") + "For \(url.absoluteString)"
        }
        guard let template else { return summary }
        var lines = template.replacing("\r\n", with: "\n").components(separatedBy: "\n")
        // Under the template's own description heading if it has one, otherwise above the whole template.
        guard let heading = lines.firstIndex(where: { $0.contains(/^#+\s.*(summary|description|overview|what|change)/.ignoresCase()) }) else {
            return summary.isEmpty ? template : summary + "\n\n" + template
        }
        lines.insert(contentsOf: ["", summary], at: heading + 1)
        return lines.joined(separator: "\n")
    }

    /// The report without what it tells the user about committing, pushing and pull requests: "I did not push
    /// or open a PR." is no longer true once anyone else reads it.
    static func withoutTalkOfShipping(_ report: String) -> String {
        // The product may push and commit things too, so who did it or where to must sound like git.
        let shipping = [
            /(?:\b(?:not|nothing|never|without)|n['’]t)\b.{0,30}\b(?:open|opened|opening|create|created|creating)\b.{0,12}\b(?:pull request|PR)\b/,
            /(?:\b(?:I|branch|origin|remote|commits?|committed|pull request|PR)\b.{0,60}|^\W*(?:(?:it|this|(?:the |all |my )?(?:changes?|work|code|fix))\b.{0,12})?)(?:\b(?:not|nothing|never|without)|n['’]t)\b.{0,30}\bpush(?:ed|ing)?(?= or\b| and\b| it\b| them\b| this\b| anything\b| any of\b| yet\b| anywhere\b| the (?:branch|changes?|commits?|work)\b| to (?:origin|the remote|a remote|any remote|GitHub|main|master|`|redcar\/)|[.,;:!)]|\s*$)/,
            /\bnothing (?:is|was|has been) pushed(?= yet\b| or\b| anywhere\b| to (?:origin|the remote|a remote|any remote|GitHub)\b|[.,;:!)]|\s*$)/,
            /\bno (?:pull request|PR)\b/,
            /\bcommitted\b.{0,20}\b(?:(?:as|on) `|(?:as|on|to|in) (?:`?redcar\/|the branch\b|one commit\b|`?[0-9a-f]{7,40}\b))/,
            /\b(?:work|changes?|everything|it|all)\b.{0,12}\b(?:is|are|was|were|been|['’]s) committed(?= but\b| locally\b| here\b| (?:on|to) (?:the|this|a|its|my) (?:[\w-]+ )?branch\b| in (?:\w+ )?(?:separate )?commits?\b|[.;:!)]|\s*$)/,
            /\bI(?:['’]ve| have)? committed\b/,
            /\b(?:ready|want me|should I|shall I|you can|let me know|when(?:ever)? you(?: are|['’]re| want| like| say))\b.{0,60}\b(?:push(?= it\b| them\b| this\b| or\b| and\b| the (?:branch|changes?|commits?)\b| to (?:origin|the remote|GitHub)\b| when| if\b|[.,;:!?)]|\s*$)|(?:pull request|PR)\b)/,
        ].map { $0.ignoresCase() }
        var isCode = false
        let lines = report.components(separatedBy: "\n").compactMap { line -> String? in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { isCode.toggle(); return line }
            guard !isCode else { return line }
            var kept = "", isWhole = true
            line.enumerateSubstrings(in: line.startIndex..., options: [.bySentences, .localized]) { sentence, _, _, _ in
                guard let sentence else { return }
                if shipping.contains(where: sentence.contains) { isWhole = false } else { kept += sentence }
            }
            return isWhole ? line : kept.contains(/\w/) ? kept.replacing(/\s+$/, with: "") : nil
        }
        return lines.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where GitHub looks for a template, in its order. Letter case doesn't matter there.
    static func pullRequestTemplate(in top: String) -> String? {
        let files = FileManager.default
        for folder in [top + "/.github", top, top + "/docs"] {
            guard let names = try? files.contentsOfDirectory(atPath: folder).sorted() else { continue }
            func file(_ folder: String, _ names: [String]) -> String? {
                names.lazy.compactMap { files.contents(atPath: folder + "/" + $0) }.first { $0.count <= 60_000 }
                    .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            if let text = file(folder, names.filter { ["pull_request_template.md", "pull_request_template.txt", "pull_request_template"].contains($0.lowercased()) }) { return text }
            // Several templates in a folder are for a person to choose from. One is as good as a file.
            if let choices = names.first(where: { $0.lowercased() == "pull_request_template" }),
               let templates = try? files.contentsOfDirectory(atPath: folder + "/" + choices).filter({ $0.lowercased().hasSuffix(".md") }), templates.count == 1,
               let text = file(folder + "/" + choices, templates) { return text }
        }
        return nil
    }

    public func commit(at path: String, message: String, asShown plan: ShipPlan) async throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw HostError("Write a commit message first.") }
        let git = try await checkout(path)
        let status = try await git.status()
        guard !status.isEmpty else { throw HostError("There is nothing to commit.") }
        guard !status.contains(where: \.isConflict) else { throw HostError("There are merge conflicts to resolve first.") }
        // Git would record only a pointer to it, and its files would be missing for everyone else.
        if let nested = status.first(where: { $0.isUntracked && $0.path.hasSuffix("/") }) {
            throw HostError("“\(nested.path)” is a git repository of its own, so its files can’t be committed here. Move or ignore it first.")
        }
        try await check(plan, in: git) { [$0.branch, $0.head] + $0.uncommittedFiles.sorted() }
        let staged = try await git.change(["add", "--all"], timeout: .seconds(300))
        guard staged.succeeded else { throw HostError("Git couldn’t stage the changes.\(staged.output.asDetail)") }
        // Without the clean-up option a line starting with # could be dropped as a comment.
        let result = try await git.change(["commit", "--cleanup=whitespace", "--file=-"], input: Data((message + "\n").utf8), timeout: .seconds(900))
        guard result.succeeded else {
            let signing = ["failed to sign", "signing failed", "Couldn't sign", "Couldn't load public key", "incorrect passphrase supplied", "user.signingkey"]
            if signing.contains(where: result.output.contains) {
                throw HostError("Git is set to sign commits, but couldn’t sign this one. The key may need its passphrase or your approval: commit once in Terminal, then try again.\(result.output.asDetail)")
            }
            throw HostError("The commit didn’t go through. Your changes are still here.\(result.output.asDetail)")
        }
    }

    public func push(at path: String, asShown plan: ShipPlan) async throws {
        let git = try await checkout(path)
        guard let branch = await git.currentBranch() else { throw HostError("No branch is checked out here, so there is nothing to push.") }
        guard let head = await git.commit("HEAD") else { throw HostError("There are no commits to push yet.") }
        guard await git.remoteURL() != nil else { throw HostError("This repository has no remote called origin to push to.") }
        try await check(plan, in: git) { [$0.branch, $0.head, $0.remote] }
        let ref = "refs/heads/" + branch
        // The commit itself and the full name, so neither a push setting nor an agent still at work can send anything else.
        let result = try await git.change(["push", "--no-follow-tags", "origin", "\(head):\(ref)"], timeout: .seconds(1_800))
        guard !result.succeeded else {
            // As --set-upstream would, which needs a branch rather than a commit.
            for (key, value) in [("remote", "origin"), ("merge", ref)] { _ = try? await git.change(["config", "branch.\(branch).\(key)", value], timeout: .seconds(60)) }
            return await git.learnRemoteBranch(branch)
        }
        if result.output.contains("(fetch first)") || result.output.contains("(non-fast-forward)") {
            throw HostError("“\(branch)” has commits on origin that aren’t here, so the push was refused. Ask the agent to bring them in, then push again.")
        }
        if ["Permission denied (", "could not read Username", "could not read Password", "Authentication failed", "Host key verification failed"].contains(where: result.output.contains) {
            throw HostError("Origin didn’t accept this Mac’s sign-in. Push once in Terminal, then try again.\(result.output.asDetail)")
        }
        throw HostError("The push didn’t go through.\(result.output.asDetail)")
    }
}
#endif
