#if os(macOS)
import Foundation
import RedcarModel

extension Git {
    /// Runs `gh` without prompts or colour. Throws `Shell.missing("gh")` if it isn't installed.
    static func gh(_ arguments: [String], in folder: String? = nil, environment: [String: String], input: Data? = nil, timeout: Duration = .seconds(60)) async throws -> Shell.Output {
        let environment = await Self.environment(adding: [
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1",
            "NO_COLOR": "1", "CLICOLOR_FORCE": "0", "GH_FORCE_TTY": "", "GH_DEBUG": "",
        ].merging(environment) { _, new in new })
        return try await Shell.run("gh", arguments, in: folder, environment: environment, input: input, timeout: timeout)
    }

    /// Where its remotes are, origin first. With `gitFolder`, git looks nowhere else for the repository.
    func remoteAddresses(gitFolder: String? = nil) async -> [GitHubAddress] {
        // "origin<TAB>git@github.com:owner/name.git (fetch)"
        let remotes = ((try? await text((gitFolder.map { ["--git-dir=" + $0] } ?? []) + ["remote", "-v"])) ?? "").split(separator: "\n").compactMap { line -> (name: Substring, address: String)? in
            let parts = line.split(whereSeparator: \.isWhitespace)
            return parts.count == 3 && parts[2] == "(fetch)" ? (parts[0], String(parts[1])) : nil
        }
        return (remotes.filter { $0.name == "origin" } + remotes.filter { $0.name != "origin" }).compactMap { GitHubAddress($0.address) }
    }
}

extension GitWorker {
    private func gh(_ arguments: [String], in folder: String, input: Data? = nil) async throws -> Shell.Output {
        do {
            return try await Git.gh(arguments, in: folder, environment: environment, input: input)
        } catch let error as HostError where error == Shell.missing("gh") {
            throw HostError("Pull requests need the GitHub command line tool. Install it with “brew install gh”, then run “gh auth login” in Terminal.")
        }
    }

    public func openPullRequest(at path: String, title: String, body: String, draft: Bool, asShown plan: ShipPlan) async throws -> Agent.PullRequest {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw HostError("Give the pull request a title first.") }
        let git = try await checkout(path)
        guard let branch = await git.currentBranch() else { throw HostError("No branch is checked out here, so there is nothing to open a pull request for.") }
        guard let base = await git.base(), await git.remoteURL() != nil else { throw HostError("This repository has no remote called origin to open a pull request on.") }
        guard branch != base.name else { throw HostError("This is “\(branch)” itself. A pull request needs a branch of its own.") }
        try await check(plan, in: git) { [$0.branch, $0.head, $0.remote, $0.base] }
        await git.learnRemoteBranch(branch)
        let pushed = await git.existing(["refs/remotes/origin/" + branch])
        guard !pushed.isEmpty, try await git.countCommits(on: "HEAD", notOn: pushed) == 0 else {
            throw HostError("Push the branch first, so the pull request has everything in it.")
        }

        let output = try await gh(["pr", "create", "--base=" + base.name, "--title=" + title, "--body-file=-"] + (draft ? ["--draft"] : []), in: git.folder, input: Data(body.utf8))
        if output.succeeded, let created = Self.createdPullRequest(output.text, draft: draft) { return created }
        // It may exist already, or `gh` may have worded its answer in a new way.
        if output.succeeded || output.errorText.contains("already exists"),
           let existing = await pullRequests(project: git.folder, branches: [branch])[branch] { return existing }
        if output.succeeded { throw HostError("The pull request was created, but Redcar couldn’t read its address. Look for it on GitHub.") }
        // It ends with advice to sign in, which helps only with a company's own GitHub.
        if output.errorText.contains("known GitHub host") {
            throw HostError("This project’s origin isn’t on GitHub, so Redcar can’t open a pull request for it. If it is your company’s own GitHub, sign in to that first: run “gh auth login” in Terminal.")
        }
        if output.errorText.contains("gh auth login") {
            throw HostError("Sign in to GitHub first: run “gh auth login” in Terminal.")
        }
        throw HostError("GitHub didn’t create the pull request.\(output.errorText.tidiedOutput.asDetail)")
    }

    /// `gh pr create` prints the new pull request's address.
    static func createdPullRequest(_ output: String, draft: Bool) -> Agent.PullRequest? {
        output.split(whereSeparator: \.isWhitespace).reversed().lazy.compactMap { word -> Agent.PullRequest? in
            guard word.hasPrefix("https://"), let url = URL(string: String(word)),
                  url.pathComponents.dropLast().last == "pull", let number = Int(url.lastPathComponent) else { return nil }
            return Agent.PullRequest(number: number, url: url, state: draft ? .draft : .open)
        }.first
    }

    public func repositories(at path: String) async -> [String] {
        await git(path).remoteAddresses().map(\.repository)
    }

    public func currentRepository(at path: String) async -> String? {
        guard let address = await git(path).remoteURL().flatMap(GitHubAddress.init), address.enterpriseHost == nil else { return nil }
        guard let answer = try? await gh(["api", "repos/\(address.repository)", "--jq", ".full_name", "--hostname", "github.com"], in: path), answer.succeeded else { return nil }
        return answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func ownBranch(at path: String, since date: Date) async -> String? {
        let git = git(path)
        func log(_ name: String) async -> [(time: TimeInterval, commit: String, deed: String)] {
            let lines = (try? await git.text(["log", "--walk-reflogs", "--date=unix", "--format=%gd%x09%H%x09%gs", name, "--"])) ?? ""
            return lines.split(whereSeparator: \.isNewline).reversed().compactMap { line in
                let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, let time = parts[0].firstMatch(of: /@\{(\d+)\}$/).flatMap({ TimeInterval($0.output.1) }) else { return nil }
                return (time, String(parts[1]), String(parts[2]))
            }
        }
        // Git counts whole seconds.
        guard let branch = await git.currentBranch(), case let entries = await log("refs/heads/" + branch), let first = entries.first, first.time + 1 >= date.timeIntervalSince1970 else { return nil }
        // All checkouts share the logs of the branches, but each has one of its own of what was checked out there.
        let here = await log("HEAD")
        guard here.contains(where: { abs($0.time - first.time) <= 1 }),
              // "gh pr checkout" and "git switch" make a branch from the one of that name on the remote, or fetch into it.
              let source = first.deed.wholeMatch(of: /branch: Created from (.+)/).map({ String($0.output.1) }), !source.hasSuffix("/" + branch) else { return nil }
        let isNamed = source != "HEAD" && source != "FETCH_HEAD" && !source.contains(/^[0-9a-f]{7,64}$/)
        let starts = [await git.base()?.ref, isNamed ? source : nil].compactMap(\.self)
        /// Something that isn't anyone else's unfinished work: from where branches begin, or committed here.
        func isFine(_ commit: String) async -> Bool {
            if here.contains(where: { $0.commit == commit && $0.deed.hasPrefix("commit") }) { return true }
            for start in starts where (try? await git.run(["merge-base", "--is-ancestor", commit, start]))?.succeeded == true { return true }
            return false
        }
        guard await isFine(first.commit) else { return nil }
        // Nor may it have been moved to what somebody had pushed, before anything was committed.
        for entry in entries.dropFirst().prefix(while: { !$0.deed.hasPrefix("commit") }) where entry.deed.contains(/^(reset|pull|merge|fetch)\b/) {
            guard await isFine(entry.commit) else { return nil }
        }
        return branch
    }

    public func pullRequests(project: String, branches: [String]) async -> [String: Agent.PullRequest] {
        await pullRequests(project: project, branches: branches, includingEarlier: false)
    }

    /// With `includingEarlier`, also those that are over and that the branch has gone on from since.
    func pullRequests(project: String, branches: [String], includingEarlier: Bool) async -> [String: Agent.PullRequest] {
        guard !branches.isEmpty, let git = try? await checkout(project), let remote = await git.remoteURL() else { return [:] }
        // Pull requests from the default branch are releases and the like, never an agent's.
        let base = await git.base()?.name
        let branches = Array(Set(branches).subtracting([base ?? "", ""])).sorted().prefix(100)
        guard !branches.isEmpty else { return [:] }

        let origin = GitHubAddress(remote)
        var arguments = ["api", "graphql", "-F", "owner={owner}", "-F", "name={repo}", "-f", "query=" + PullRequestQuery.text(count: branches.count)]
        for (index, branch) in branches.enumerated() { arguments += ["-f", "b\(index)=\(branch)"] }
        if let host = origin?.enterpriseHost { arguments += ["--hostname", host] }
        guard let output = try? await gh(arguments, in: git.folder) else { return [:] }

        var found: [String: Agent.PullRequest] = [:]
        for (index, candidates) in PullRequestQuery.parse(output.stdout) where branches.indices.contains(index) {
            let branch = branches[index]
            let own = candidates.filter { $0.isFrom(owner: origin?.owner) }
            if let open = own.first(where: { $0.state == "OPEN" }) {
                found[branch] = open.model
            } else if let latest = own.first {
                let isStale = includingEarlier ? false : await isStale(latest, branch: branch, in: git)
                if !isStale { found[branch] = latest.model }
            }
        }
        return found
    }

    /// Whether a closed or merged pull request leaves out work that is on the branch now. It then belongs to
    /// an earlier branch of the same name, or to a round of work that is over.
    private func isStale(_ pullRequest: PullRequestQuery.PullRequest, branch: String, in git: Git) async -> Bool {
        guard let head = pullRequest.headRefOid else { return false }
        // Status 1 is a plain no. Others mean git doesn't know the commit or the branch, which proves nothing.
        return (try? await git.run(["merge-base", "--is-ancestor", "refs/heads/" + branch, head]))?.status == 1
    }
}

/// One question to GitHub for any number of branches.
enum PullRequestQuery {
    static func text(count: Int) -> String {
        let variables = (0..<count).map { ",$b\($0):String!" }.joined()
        let fields = "number url state isDraft headRefOid isCrossRepository headRepositoryOwner{login} reviewDecision reviewRequests{totalCount} latestOpinionatedReviews(first:20){nodes{state}} commits(last:1){nodes{commit{statusCheckRollup{state}}}}"
        let branches = (0..<count).map { "b\($0):pullRequests(headRefName:$b\($0),first:10,orderBy:{field:CREATED_AT,direction:DESC}){nodes{\(fields)}}" }.joined(separator: " ")
        return "query($owner:String!,$name:String!\(variables)){repository(owner:$owner,name:$name){\(branches)}}"
    }

    /// Pull requests by the branch's place in the question, newest first. Skips anything it can't read.
    static func parse(_ data: Data) -> [Int: [PullRequest]] {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), let branches = answer.data?.repository else { return [:] }
        return branches.reduce(into: [:]) { result, branch in
            guard let index = Int(branch.key.dropFirst()) else { return }
            result[index] = branch.value?.nodes?.compactMap(\.value) ?? []
        }
    }

    private struct Answer: Decodable {
        struct Content: Decodable { var repository: [String: Nodes<PullRequest>?]? }
        var data: Content?
    }

    struct Nodes<Element: Decodable>: Decodable { var nodes: [Lenient<Element>]? }

    /// Nil instead of an error, so that one odd entry doesn't lose the rest.
    struct Lenient<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }

    struct PullRequest: Decodable {
        struct Owner: Decodable { var login: String }
        struct Count: Decodable { var totalCount: Int }
        struct Review: Decodable { var state: String }
        struct Commit: Decodable {
            struct Details: Decodable {
                struct Rollup: Decodable { var state: String }
                var statusCheckRollup: Rollup?
            }
            var commit: Details
        }

        var number: Int
        var url: URL
        var state: String
        var isDraft: Bool
        var headRefOid: String?
        var isCrossRepository: Bool?
        var headRepositoryOwner: Owner?
        var reviewDecision: String?
        var reviewRequests: Count?
        var latestOpinionatedReviews: Nodes<Review>?
        var commits: Nodes<Commit>?

        /// Someone else's fork can have a branch of the same name.
        func isFrom(owner: String?) -> Bool {
            // Not comparing names here also covers an origin address from before the owner was renamed.
            guard isCrossRepository == true, let owner else { return isCrossRepository != true }
            return headRepositoryOwner?.login.lowercased() == owner.lowercased()
        }

        var model: Agent.PullRequest {
            Agent.PullRequest(number: number, url: url, state: modelState, checks: checks, review: review)
        }

        private var modelState: Agent.PullRequest.State {
            switch state {
            case "MERGED": .merged
            case "CLOSED": .closed
            default: isDraft ? .draft : .open
            }
        }

        private var checks: Agent.PullRequest.Checks {
            switch commits?.nodes?.last?.value?.commit.statusCheckRollup?.state {
            case "SUCCESS": .passed
            case "FAILURE", "ERROR": .failed
            case "PENDING", "EXPECTED": .running
            default: .none
            }
        }

        private var review: Agent.PullRequest.Review {
            let states = latestOpinionatedReviews?.nodes?.compactMap(\.value?.state) ?? []
            switch reviewDecision {
            case "APPROVED": return .approved
            case "CHANGES_REQUESTED": return .changesRequested
            // GitHub makes no decision when the repository doesn't require reviews.
            case nil where states.contains("CHANGES_REQUESTED"): return .changesRequested
            case nil where states.contains("APPROVED"): return .approved
            case nil where (reviewRequests?.totalCount ?? 0) == 0: return .none
            default: return .waiting
            }
        }
    }
}

extension PullRequestQuery.Lenient: Sendable where Value: Sendable {}

/// Host, owner and name from any form a remote's address can take.
struct GitHubAddress: Equatable {
    var host: String
    var owner: String
    var name: String

    init?(_ remote: String) {
        // https://host/owner/repo.git, ssh://git@host:22/owner/repo.git or git@host:owner/repo.git
        let match = remote.firstMatch(of: /^(?:[a-z+]+:\/\/)?(?:[^\/@]+@)?([^\/:@]+)(?::[0-9]+(?=\/))?[\/:]\/?([^\/]+)\/([^\/]+?)(?:\.git)?\/?$/)
        guard let match else { return nil }
        (host, owner, name) = (String(match.output.1).lowercased(), String(match.output.2), String(match.output.3))
    }

    /// Nil for github.com, and for an alias from the ssh configuration, which `gh` can't use.
    var enterpriseHost: String? {
        // People with two accounts call the second one something like "github.com-work".
        host.contains(".") && host.wholeMatch(of: /(.+\.)?github\.com([\-_][^.]*)?/) == nil ? host : nil
    }

    /// `owner/name` on github.com. Elsewhere the host comes first, so that nobody takes it for the one of that name on GitHub.
    var repository: String { (enterpriseHost.map { $0 + "/" } ?? "") + "\(owner)/\(name)" }
}
#endif
