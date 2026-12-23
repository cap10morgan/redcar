#if os(macOS)
import Foundation
import RedcarModel

/// Which work to look for: that of one agent.
public struct UnpushedQuestion: Sendable {
    /// Where the agent works, the project that belongs to, and the branch made for it, if one was.
    var path: String
    var project: String
    var branch: String?
    /// When the agent began. What was left on other branches before isn't its work. Nil for only what is
    /// checked out now.
    var since: Date?
    /// What the last look found.
    var known: Agent.Unpushed?
    /// Skips the files, when only branches have moved.
    var onlyCommits = false
    /// Asks the remote whether the agent's branch is still there. Git doesn't notice when one is deleted.
    var doubtsRemote = false
}

public enum UnpushedNews: Sendable {
    /// Right as far as it goes, while something slow is still being worked out.
    case early(Agent.Unpushed)
    /// A remote knew something that git here didn't.
    case lookAgain
}

/// Where the things are that `unpushed` depends on, as real paths.
public struct WatchedFolder: Hashable, Sendable {
    /// The folder itself.
    var folder: String
    /// What git keeps for this checkout alone. Nil if it isn't a git repository.
    var own: String?
    /// What git keeps for all checkouts of the repository. The same as `own` for the main one.
    var shared: String?

    /// What a change at `path` means for this folder: `own` that anything in it may be different, and `shared`
    /// that branches may have moved. With `below`, macOS has lost count of what changed there, and anything may have.
    func isTouched(at path: String, below: Bool = false) -> (own: Bool, shared: Bool) {
        func isIn(_ folder: String?) -> Bool { folder.map { (path + "/").hasPrefix($0 + "/") } ?? false }
        func isAbove(_ folder: String?) -> Bool { !below ? false : folder.map { ($0 + "/").hasPrefix(path.hasSuffix("/") ? path : path + "/") } ?? false }
        // Git writes these all the time, and nothing follows from them.
        if isIn(shared?.appending("/objects")) || isIn(shared?.appending("/logs")) || isIn(own?.appending("/logs")) { return (false, false) }
        let isOfAnother = isIn(shared?.appending("/worktrees")) && (own == shared || !isIn(own))
        let isOwn = isAbove(folder) || isAbove(own) || !isOfAnother && (isIn(own) || isIn(folder) && !isIn(shared))
        return (isOwn, isAbove(shared) || isIn(shared) && !isIn(shared?.appending("/worktrees")))
    }
}

extension GitWorker {
    /// What an agent's folder has that no remote has. Nil if there is no git repository.
    ///
    /// Throws when git can't tell. That must never be taken for "everything is pushed", and neither must
    /// a folder that is gone.
    public func unpushed(_ question: UnpushedQuestion, tell: @escaping @Sendable (UnpushedNews) -> Void) async throws -> Agent.Unpushed? {
        let isThere = FileManager.default.fileExists(atPath: question.path)
        guard let top = try await topLevel(isThere ? question.path : question.project) else { return nil }
        let git = git(top)
        var found = Agent.Unpushed(files: 0, commits: 0, hasRemote: true, inside: question.known?.inside ?? 0)
        let remotes = try await git.text(["remote"]).split(separator: "\n").map(String.init)
        found.hasRemote = !remotes.isEmpty
        let shared = await git.sharedFolder()

        var history = Visits(), tips: [String]
        if isThere {
            found.files = if question.onlyCommits, let known = question.known { known.files } else { try await git.status().count }
            history = await git.visits(since: question.since)
            found.stashes = await git.stashes(from: history, since: question.since)
            tips = try await git.commits(named: history.branches + [question.branch].compactMap(\.self).map { "refs/heads/" + $0 }, or: history.left)
            if question.since != nil, question.path != question.project { await memory.remember(history, at: question.path, in: shared) }
        } else {
            // The commits outlive the folder, on the branches that were checked out there.
            history = await memory.visits(at: question.path, in: shared)
            found.stashes = await git.stashes(from: history, since: question.since)
            tips = try await git.commits(named: history.branches + [question.branch].compactMap(\.self).map { "refs/heads/" + $0 }, or: history.left)
        }
        guard !tips.isEmpty else { return found }

        let base = await git.base(among: remotes)
        guard found.hasRemote else {
            // Without a remote nothing is ever pushed. What counts is what the agent did.
            var commits = Set(try await git.commits(on: tips, notOn: base.map { [$0.ref] } ?? []))
            if let since = question.since { commits.formUnion(try await git.commits(on: tips, notOn: [], since: since)) }
            found.commits = commits.count
            if isThere { found.away = try await git.count(of: commits, awayFrom: tips) }
            return found
        }
        var pushed = await memory.pushed(in: shared, git)
        var commits = try await git.commits(on: tips, notOn: pushed)
        if !commits.isEmpty || question.doubtsRemote {
            let isOurs = commits.allSatisfy(history.made.contains)
            if !isOurs || question.doubtsRemote, let remote = remotes.count == 1 ? remotes[0] : remotes.first(where: { $0 == "origin" }) ?? remotes.first {
                // In the background: it takes the network, and may take for ever.
                await memory.ask(git, shared, remote: remote, branch: question.branch, about: commits, isUrgent: question.doubtsRemote) { tell(.lookAgain) }
            } else if let remote = await git.remoteWithoutRecords(remotes) {
                await memory.ask(git, shared, remote: remote, branch: question.branch, about: commits) { tell(.lookAgain) }
            }
        }
        // Merged by squashing: the same work is on the default branch in another commit.
        if !commits.isEmpty, let base, base.ref.hasPrefix("refs/remotes/"), let start = await git.commit(base.ref) {
            for tip in tips where !(try await git.commits(on: [tip], notOn: pushed, most: 1)).isEmpty {
                if await memory.isKnownApart(tip, from: start) { continue }
                found.commits = commits.count
                if isThere { found.away = try await git.count(of: Set(commits), awayFrom: tips) }
                tell(.early(found))
                if await isSquashed(tip, into: start, in: git) {
                    // It stays true, whatever happens to the default branch later.
                    await memory.remember([tip], in: shared)
                } else {
                    await memory.knowApart(tip, from: start)
                }
            }
            pushed = await memory.pushed(in: shared, git)
            commits = try await git.commits(on: tips, notOn: pushed)
        }
        found.commits = commits.count
        found.away = isThere ? try await git.count(of: Set(commits), awayFrom: tips) : 0
        return found
    }

    /// How many repositories inside the folder have work that is nowhere else: submodules, clones in folders
    /// that git ignores, or anything in a folder that isn't a repository itself. Slow in a large folder.
    public func repositoriesWithWork(in path: String) async throws -> Int {
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        let git = git(try await topLevel(path) ?? path)
        return try await git.repositoriesInside().reduce(into: 0) { count, inner in count += inner.work == nil ? 0 : 1 }
    }

    public func folderToWatch(for path: String) async -> WatchedFolder {
        let folders = (try? await git(path).text(["rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir"]))?.split(separator: "\n").map { String($0).realPath } ?? []
        return WatchedFolder(folder: path.realPath, own: folders.first, shared: folders.last)
    }

    /// Every branch and what it is at, for telling which moved.
    public func refs(in folder: String) async -> [String: String]? {
        let output = try? await git(folder).text(["--git-dir=" + folder, "for-each-ref", "--format=%(refname) %(objectname)"])
        return output?.split(separator: "\n").reduce(into: [:]) { refs, line in
            let parts = line.split(separator: " ")
            if parts.count == 2 { refs[String(parts[0])] = String(parts[1]) }
        }
    }

    /// Nil only for a folder that certainly isn't in a repository. Git says the same about a worktree whose
    /// repository was moved or is on a disk that isn't there.
    private func topLevel(_ path: String) async throws -> String? {
        guard FileManager.default.fileExists(atPath: path) else { throw HostError("The folder “\(path)” isn’t there.") }
        if let top = try await git(path).topLevel() { return top }
        var folder = path.realPath
        while !FileManager.default.fileExists(atPath: folder + "/.git") {
            if folder == "/" || folder.isEmpty { return nil }
            folder = (folder as NSString).deletingLastPathComponent
        }
        throw HostError("“\(folder)” belongs to a git repository that can’t be found.")
    }
}

/// What a checkout's own log says about where it has been.
struct Visits: Sendable {
    /// Branches that were checked out, as full names, and `HEAD`.
    var branches: [String] = []
    /// Commits that were checked out without a branch, and left.
    var left: [String] = []
    /// The commit that is checked out without a branch.
    var detached: String?
    /// Commits made here, and so on no remote before someone pushes them.
    var made: Set<String> = []
    /// Everything that was ever checked out.
    var seen: Set<String> = []
}

extension Git {
    func visits(since: Date?) async -> Visits {
        var visits = Visits(branches: ["HEAD"])
        let log = (try? await text(["log", "--walk-reflogs", "--max-count=2000", "--date=unix", "--format=%gd%x09%H%x09%gs", "HEAD", "--"])) ?? ""
        for line in log.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let sha = String(parts[1]), deed = parts[2]
            visits.seen.insert(sha)
            let isMove = ["checkout:", "clone:", "reset:", "branch:"].contains(where: deed.hasPrefix) || deed.contains("ast-forward") || deed.contains("(start)")
            if !isMove { visits.made.insert(sha) }
            // "HEAD@{1766433600}"
            guard let since, let at = parts[0].firstMatch(of: /@\{(\d+)/).flatMap({ TimeInterval($0.1) }), at >= since.timeIntervalSince1970.rounded(.down) else { continue }
            guard let move = deed.wholeMatch(of: /checkout: moving from (.+) to (.+)/) else { continue }
            for name in [String(move.1), String(move.2)] {
                if name.wholeMatch(of: /[0-9a-f]{40}|[0-9a-f]{64}/) != nil { visits.left.append(name) } else { visits.branches.append("refs/heads/" + name) }
            }
        }
        if let now = await currentBranch() { visits.branches.append("refs/heads/" + now) } else { visits.detached = await commit("HEAD") }
        // Git is on no branch in the middle of these, but goes back to one.
        if let own = try? await text(["rev-parse", "--absolute-git-dir"]) {
            for file in ["rebase-merge/head-name", "rebase-apply/head-name", "BISECT_START"] {
                guard let name = try? String(contentsOfFile: own + "/" + file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                visits.branches.append(name.hasPrefix("refs/") ? name : "refs/heads/" + name)
            }
        }
        visits.branches = Array(Set(visits.branches))
        visits.left = Array(Set(visits.left))
        return visits
    }

    /// Stashes belong to the whole repository. Those made here say so by their branch, or by the commit they start from.
    func stashes(from visits: Visits, since: Date?) async -> Int {
        guard let since else { return 0 }
        let list = (try? await text(["stash", "list", "--format=%ct%x09%P%x09%gs"])) ?? ""
        return list.split(separator: "\n").count { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let made = TimeInterval(parts[0]), made >= since.timeIntervalSince1970.rounded(.down) else { return false }
            // "WIP on redcar/x: 1a2b3c4 Subject" or "On redcar/x: words"
            guard let branch = parts[2].firstMatch(of: #/^(?:WIP on|On) (.+?): /#)?.1, branch != "(no branch)" else {
                return parts[1].split(separator: " ").first.map { visits.seen.contains(String($0)) } ?? false
            }
            return visits.branches.contains("refs/heads/" + branch)
        }
    }

}

private extension Git {
    /// The commits that those of `names` that exist are at, and those of `others` that do.
    func commits(named names: [String], or others: [String]) async throws -> [String] {
        let wanted = Array(Set(names)).sorted() + others
        guard !wanted.isEmpty else { return [] }
        let found = try await data(["cat-file", "--batch-check=%(objectname) %(objecttype)"], input: Data(wanted.map { $0 + "\n" }.joined().utf8))
        var commits: [String] = []
        for line in String(decoding: found, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 2, parts[1] == "commit", !commits.contains(String(parts[0])) { commits.append(String(parts[0])) }
        }
        return commits
    }

    /// The commits on `tips` that aren't on `others`. No agent makes more than a few thousand.
    func commits(on tips: [String], notOn others: [String], since: Date? = nil, most: Int = 5_000) async throws -> [String] {
        let since = since.map { ["--since=\(Int($0.timeIntervalSince1970))"] } ?? []
        // Without the last word git takes a file called "head" for a commit. Objects can be cleaned away.
        let output = try await text(["rev-list", "--ignore-missing", "--max-count=\(most)"] + since + tips + (others.isEmpty ? [] : ["--not"] + others) + ["--"])
        return output.split(separator: "\n").map(String.init)
    }

    /// How many of `commits`, all of them on `tips`, aren't on what is checked out.
    func count(of commits: Set<String>, awayFrom tips: [String]) async throws -> Int {
        guard !commits.isEmpty else { return 0 }
        guard let head = await commit("HEAD") else { return commits.count }
        return tips == [head] ? 0 : commits.intersection(try await self.commits(on: tips, notOn: [head])).count
    }

    /// As `base()`, also when the only remote isn't called origin.
    func base(among remotes: [String]) async -> GitBase? {
        if remotes.count == 1, let remote = remotes.first, remote != "origin" {
            for name in ["HEAD", "main", "master"] where await commit("refs/remotes/\(remote)/\(name)") != nil {
                return GitBase(name: name, ref: "refs/remotes/\(remote)/\(name)")
            }
        }
        return await base()
    }

    /// A remote whose branches git keeps no records of, or not of all: then a push leaves no trace here.
    func remoteWithoutRecords(_ remotes: [String]) async -> String? {
        for remote in remotes {
            let kept = ((try? await text(["config", "--get-all", "remote.\(remote).fetch"])) ?? "").split(separator: "\n")
            if !kept.contains(where: { $0.contains("refs/heads/*:refs/remotes/") }) { return remote }
        }
        return nil
    }
}

extension Git {
    func sharedFolder() async -> String {
        ((try? await text(["rev-parse", "--path-format=absolute", "--git-common-dir"])) ?? folder).realPath
    }

    struct Inner: Sendable {
        enum Work: Sendable { case files, commits }
        var path: String
        var work: Work?
    }

    /// Other repositories inside this folder, and whether they have work that is nowhere else.
    func repositoriesInside() async throws -> [Inner] {
        let found = try await Shell.run("/usr/bin/find", [folder, "-mindepth", "2", "-name", ".git", "-prune", "-print0"], timeout: .seconds(300))
        var inner: [Inner] = []
        for path in found.stdout.split(separator: 0).map({ String(decoding: $0, as: UTF8.self) }) {
            let git = at((path as NSString).deletingLastPathComponent)
            // Something may only be called ".git". And package managers check out tags that are on no branch.
            guard (try? await git.topLevel())??.realPath == git.folder.realPath else { continue }
            var work: Inner.Work?
            if try await !git.status().isEmpty {
                work = .files
            } else {
                let stash = await git.existing(["refs/stash"]), head = await git.commit("HEAD") == nil ? [] : ["HEAD"]
                if try await !git.list(["log", "-z", "--format=%H", "--max-count=1", "--branches"] + stash + head + ["--not", "--remotes", "--tags", "--"]).isEmpty { work = .commits }
            }
            inner.append(Inner(path: git.folder, work: work))
        }
        return inner
    }
}

/// What Redcar has learned about commits that git keeps no record of: that a remote has them, or that they
/// were merged by squashing. Also what goes with a worktree's folder. Kept in a file, because a remote can only be
/// asked about its newest commits.
actor RemoteMemory {
    struct Repository: Codable {
        var pushed: [String] = []
        /// Records of remote branches that no longer exist, and the commit each was at.
        var gone: [String: String] = [:]
        /// The branches and commits that were checked out in each worktree, by its path. Its own log goes with the folder.
        var visited: [String: [String]]?
    }

    private let file: URL?
    private lazy var repositories: [String: Repository] = file.flatMap { try? JSONDecoder().decode([String: Repository].self, from: Data(contentsOf: $0)) } ?? [:]
    private var apart: Set<String> = []
    private struct Question {
        var commits: Set<String>
        var branch: String?
        var news: @Sendable () -> Void
    }
    /// By repository and remote. One is asked at a time, for everyone who wants to know.
    private var open: [String: [Question]] = [:]
    private var isAsking: Set<String> = []
    private var lastAsked: [String: ContinuousClock.Instant] = [:]
    private var answered: [Set<String>: ContinuousClock.Instant] = [:]
    private let pause: Duration

    init(file: URL?, pause: Duration = .seconds(30)) {
        self.file = file
        self.pause = pause
    }

    /// What to leave out of a count, as arguments for `git rev-list --not`.
    func pushed(in shared: String, _ git: Git) async -> [String] {
        let known = repositories[shared] ?? Repository()
        var excluded: [String] = []
        // Someone may have pushed that branch again.
        for (ref, sha) in known.gone where await git.commit(ref) == sha { excluded.append("--exclude=" + ref.trimmingPrefix("refs/remotes/")) }
        // Git cleans away commits that are on no branch any more, and then fails when it is given one.
        let pushed = known.pushed.isEmpty ? [] : (try? await git.commits(named: [], or: known.pushed)) ?? known.pushed
        return excluded + ["--remotes"] + pushed
    }

    func visits(at path: String, in shared: String) -> Visits {
        let known = repositories[shared]?.visited?[path] ?? []
        return Visits(branches: known.filter { $0.hasPrefix("refs/") }, left: known.filter { !$0.hasPrefix("refs/") })
    }

    func remember(_ visits: Visits, at path: String, in shared: String) {
        let known = visits.branches.filter { $0 != "HEAD" }.sorted() + Set(visits.left + [visits.detached].compactMap(\.self)).sorted()
        guard repositories[shared]?.visited?[path] != known else { return }
        repositories[shared, default: .init()].visited = (repositories[shared]?.visited ?? [:]).merging([path: known]) { $1 }
        save()
    }

    func forgetVisits(at path: String, in shared: String) {
        guard repositories[shared]?.visited?.removeValue(forKey: path) != nil else { return }
        save()
    }

    func remember(_ commits: Set<String>, in shared: String) {
        guard !commits.isEmpty else { return }
        repositories[shared, default: .init()].pushed.removeAll(where: commits.contains)
        repositories[shared, default: .init()].pushed += commits.sorted()
        repositories[shared]?.pushed = (repositories[shared]?.pushed ?? []).suffix(500)
        save()
    }

    func isKnownApart(_ tip: String, from base: String) -> Bool { apart.contains(tip + base) }
    func knowApart(_ tip: String, from base: String) {
        if apart.count > 5_000 { apart = [] }
        apart.insert(tip + base)
    }

    /// Asks a remote which of `commits` it has, and calls `news` if that was any. Not again for the same ones
    /// for a while, and never waits for it.
    func ask(_ git: Git, _ shared: String, remote: String, branch: String?, about commits: [String], isUrgent: Bool = false, news: @escaping @Sendable () -> Void) {
        let key = shared + "\0" + remote, commits = Set(commits)
        if !isUrgent, let last = answered[commits], last.duration(to: .now) < .seconds(600) { return }
        if answered.count > 500 { answered = [:] }
        answered[commits] = .now
        open[key, default: []].append(Question(commits: commits, branch: branch, news: news))
        guard isAsking.insert(key).inserted else { return }
        Task {
            while let next = open[key], !next.isEmpty {
                if let last = lastAsked[key], case let wait = pause - last.duration(to: .now), wait > .zero { try? await Task.sleep(for: wait) }
                let questions = open.removeValue(forKey: key) ?? []
                let heads = await heads(of: remote, git)
                lastAsked[key] = .now
                guard let heads else {
                    // Asked again at the next look, when the remote may answer.
                    questions.forEach { answered[$0.commits] = nil }
                    continue
                }
                for question in questions where await learn(from: heads, about: question, git, shared, remote) { question.news() }
            }
            isAsking.remove(key)
        }
    }

    private func heads(of remote: String, _ git: Git) async -> [String: String]? {
        guard let listed = try? await git.run(["ls-remote", "--", remote], timeout: .seconds(20)), listed.succeeded else { return nil }
        return listed.text.split(separator: "\n").reduce(into: [:]) { heads, line in
            let parts = line.split(separator: "\t")
            if parts.count == 2 { heads[String(parts[1])] = String(parts[0]) }
        }
    }

    private func learn(from heads: [String: String], about question: Question, _ git: Git, _ shared: String, _ remote: String) async -> Bool {
        let known = question.commits.intersection(heads.values)
        remember(known, in: shared)
        guard let branch = question.branch else { return !known.isEmpty }
        let record = "refs/remotes/\(remote)/\(branch)", before = repositories[shared]?.gone[record]
        let now = heads["refs/heads/" + branch] == nil ? await git.commit(record) : nil
        guard now != before else { return !known.isEmpty }
        repositories[shared, default: .init()].gone[record] = now
        save()
        return true
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(repositories) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
#endif
