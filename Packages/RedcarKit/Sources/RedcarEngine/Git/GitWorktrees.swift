#if os(macOS)
import Foundation
import RedcarModel

extension GitWorker {
    /// Redcar only ever removes checkouts of branches that start with this.
    static let branchPrefix = "redcar/"

    public func makeWorktree(for project: Project, name: String) async throws -> Worktree {
        guard let top = try await git(project.path).topLevel() else {
            throw HostError("“\(project.name)” isn’t a git repository, so an agent can’t have its own worktree there.")
        }
        let main = git(top)
        // Offline is fine: start from what the last fetch brought.
        let fetchProblem = await turns.fetch(main)
        guard let base = await main.base(), let start = await main.commit(base.ref) else {
            throw HostError(fetchProblem ?? "“\(project.name)” has no commits yet, so there is nothing to base a worktree on. Make a first commit, then try again.")
        }

        let worktree = try await turns.take(main) { try await addWorktree(to: main, slug: Self.slug(name), at: start) }
        do {
            try await copyIncludedFiles(from: main, to: worktree.path)
            try await runSetup(project.setupScript, in: worktree.path)
            return worktree
        } catch {
            // Runs to the end even if the agent was stopped meanwhile.
            await Task { try? await turns.take(main) { await discard(worktree, of: main, at: start) } }.value
            throw error
        }
    }

    /// Lowercase letters, digits and single hyphens: safe as a folder and as a branch.
    static func slug(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        let words = latin.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let slug = words.joined(separator: "-").prefix(40)
        return slug.isEmpty ? "agent" : slug.trimmingCharacters(in: ["-"])
    }

    private func addWorktree(to main: Git, slug: String, at start: String) async throws -> Worktree {
        let top = main.folder as NSString
        for attempt in 1...100 {
            let name = attempt == 1 ? slug : "\(slug)-\(attempt)"
            let worktree = Worktree(path: (top.deletingLastPathComponent as NSString).appendingPathComponent("\(top.lastPathComponent)-\(name)"), branch: Self.branchPrefix + name)
            // Creating the folder first claims the name, even against another agent starting right now.
            guard mkdir(worktree.path, 0o755) == 0 else {
                if errno == EEXIST { continue }
                throw HostError("Couldn’t create “\(worktree.path)”: \(String(cString: strerror(errno))).")
            }
            // A branch left on origin counts too: pushing a new one with its name would be refused.
            guard await main.existing(["refs/heads/" + worktree.branch, "refs/remotes/origin/" + worktree.branch]).isEmpty else {
                rmdir(worktree.path)
                continue
            }
            do {
                let result = try await main.change(["worktree", "add", "--no-track", "-b", worktree.branch, worktree.path, start], timeout: .seconds(600))
                // The user's post-checkout hook can fail after a perfectly good checkout.
                guard result.succeeded || FileManager.default.fileExists(atPath: worktree.path + "/.git") else {
                    throw HostError("Git couldn’t create a worktree.\(result.output.asDetail)")
                }
                return worktree
            } catch {
                await Task { await discard(worktree, of: main, at: start) }.value
                throw error
            }
        }
        throw HostError("There are already 100 worktrees named “\(slug)”. Remove some, then try again.")
    }

    /// Takes back a worktree made a moment ago.
    private func discard(_ worktree: Worktree, of main: Git, at start: String) async {
        _ = try? await main.change(["worktree", "remove", "--force", worktree.path], timeout: .seconds(120))
        try? FileManager.default.removeItem(atPath: worktree.path)
        // Deletes the branch only if it still points where we made it.
        _ = try? await main.change(["update-ref", "-d", "refs/heads/" + worktree.branch, start], timeout: .seconds(60))
    }

    /// Copies files that git ignores and `.worktreeinclude` lists, such as `.env`.
    private func copyIncludedFiles(from main: Git, to folder: String) async throws {
        let files = FileManager.default
        guard files.fileExists(atPath: main.folder + "/.worktreeinclude") else { return }
        let listed = try await main.list(["ls-files", "-z", "--others", "--ignored", "--exclude-from=.worktreeinclude"])
        guard !listed.isEmpty else { return }
        // Exit status 1 means that none of them is ignored.
        let ignored = try await main.run(["check-ignore", "-z", "--stdin"], input: Data(listed.joined(separator: "\0").utf8))
        for path in ignored.stdout.split(separator: 0).map({ String(decoding: $0, as: UTF8.self) }) {
            let source = main.folder + "/" + path, target = folder + "/" + path
            guard let type = try? files.attributesOfItem(atPath: source)[.type] as? FileAttributeType,
                  type == .typeRegular || type == .typeSymbolicLink,
                  (try? files.attributesOfItem(atPath: target)) == nil else { continue }
            let parent = (target as NSString).deletingLastPathComponent
            do {
                try files.createDirectory(atPath: parent, withIntermediateDirectories: true)
                // The branch may have a link where the main checkout has a folder. Don't write through it.
                guard (parent.realPath + "/").hasPrefix(folder.realPath + "/") else { continue }
                try files.copyItem(atPath: source, toPath: target)
            } catch {
                throw HostError("Couldn’t copy “\(path)” into the new worktree: \(error.localizedDescription)")
            }
        }
    }

    private func runSetup(_ script: String, in folder: String) async throws {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let result = try await LoggedCommand.run(["/bin/bash", "-e", "-c", script], in: folder, environment: environment, timeout: .seconds(1_800), name: "The project’s setup script")
        guard result.succeeded else {
            throw HostError("The project’s setup script failed, so the agent didn’t start.\(result.output.asDetail)")
        }
    }

    public func removeWorktree(_ worktree: Worktree, project: String) async throws -> String? {
        let main = try await checkout(project)
        return try await turns.take(main) { try await removeWorktree(at: worktree.path, made: worktree.branch, of: main) }
    }

    private func removeWorktree(at path: String, made branch: String, of main: Git) async throws -> String? {
        let name = "“\((path as NSString).lastPathComponent)”"
        let wanted = path.realPath
        let worktrees = try await main.worktrees()
        guard let entry = worktrees.dropFirst().first(where: { $0.path.realPath == wanted }) else {
            throw HostError("\(name) isn’t a worktree of “\((main.folder as NSString).lastPathComponent)”, so Redcar won’t remove it.")
        }
        guard branch.hasPrefix(Self.branchPrefix) else { throw HostError("Redcar didn’t make \(name), so it won’t remove it.") }
        if let reason = entry.lockReason {
            throw HostError("\(name) is locked\(reason.isEmpty ? "" : " (\(reason))"), so Redcar won’t remove it.")
        }
        var hasSubmodules = false
        // Someone may have deleted the folder by hand; then only git's record of it is left.
        if FileManager.default.fileExists(atPath: entry.path) {
            let checkout = main.at(entry.path)
            let uncommitted = try await checkout.status().count
            guard uncommitted == 0 else {
                throw HostError("\(name) has \(uncommitted == 1 ? "1 file that isn’t" : "\(uncommitted) files that aren’t") committed. Commit or discard \(uncommitted == 1 ? "it" : "them") first.")
            }
            try await checkFlaggedFiles(in: checkout, name)
            hasSubmodules = try await checkRepositories(inside: checkout, worktrees, name)
            // Stashes stay in the repository, but nothing would point to them any more.
            let made = (try? FileManager.default.attributesOfItem(atPath: entry.path + "/.git")[.creationDate] as? Date) ?? .distantPast
            let stashes = await checkout.stashes(from: checkout.visits(since: made), since: made)
            guard stashes == 0 else {
                throw HostError("\(name) has \(stashes == 1 ? "1 stash" : "\(stashes) stashes"). Apply and commit \(stashes == 1 ? "it" : "them"), or drop \(stashes == 1 ? "it" : "them") first.")
            }
        }
        let base = await main.base()
        func refuse(toLose commits: Int) async throws {
            guard commits > 0 else { return }
            let words = commits == 1 ? "1 commit that isn’t" : "\(commits) commits that aren’t"
            guard await main.remoteURL() != nil else {
                throw HostError("\(name) has \(words) in \(base?.name ?? "another branch") yet. Merge \(commits == 1 ? "it" : "them") first.")
            }
            throw HostError("\(name) has \(words) pushed. Push \(commits == 1 ? "it" : "them") first.")
        }
        if entry.branch != branch {
            // A review has the pull request checked out here. Its branch, if it has one, stays: it isn't Redcar's.
            if FileManager.default.fileExists(atPath: entry.path) {
                try await refuse(toLose: try await unpushed(.init(path: entry.path, project: main.folder, branch: nil, since: nil)) { _ in }?.commits ?? 0)
            } else if entry.branch == nil, let head = entry.head {
                try await refuse(toLose: try await main.countCommits(on: head, notOn: ["--branches", "--remotes"]))
            }
        }
        await main.learnRemoteBranch(branch)
        let ref = "refs/heads/" + branch, isThere = await !main.existing([ref]).isEmpty
        let isMerged = isThere ? await isMerged(ref, into: base, in: main) : true
        // How many commits would be lost with this branch: neither on origin nor merged.
        try await refuse(toLose: isMerged ? 0 : try await main.countCommits(on: ref, notOn: ["--remotes=origin"] + (base.map { [$0.ref] } ?? [])))
        // What git remembers of origin may be out of date: a branch deleted there lives only here, and only
        // until the next `git fetch --prune`.
        var isBranchSaved = isMerged
        if !isMerged, let head = await main.remoteHead(of: branch), await main.commit(head) != nil {
            isBranchSaved = try await main.countCommits(on: ref, notOn: [head]) == 0
        }
        let left = FileManager.default.fileExists(atPath: entry.path) ? try await saveDetachedCommits(of: main.at(entry.path)) : []
        // Without --force, so git checks once more that nothing changed since. Only then it won't touch submodules at all.
        let removed = try await main.change(["worktree", "remove"] + (hasSubmodules ? ["--force"] : []) + [entry.path], timeout: .seconds(300))
        guard removed.succeeded else { throw HostError("Git couldn’t remove \(name).\(removed.output.asDetail)") }
        await memory.forgetVisits(at: path, in: main.sharedFolder())
        var kept: [String] = []
        if isBranchSaved {
            _ = try? await main.change(["branch", "-D", branch], timeout: .seconds(60))
        } else {
            kept.append("its branch \(branch), because origin doesn’t have it any more or couldn’t be asked")
        }
        if !left.isEmpty { kept.append("commits that were on no branch, now on \(left.joined(separator: " and "))") }
        return kept.isEmpty ? nil : "\(name) was removed. Redcar kept \(kept.joined(separator: ", and "))."
    }

    // MARK: Work that `git status` doesn't show

    /// Refuses if files git was told to ignore changes to have been changed.
    private func checkFlaggedFiles(in checkout: Git, _ name: String) async throws {
        // "S" is skip-worktree and small letters are assume-unchanged. Sparse checkouts flag files that aren't there.
        let flagged = try await checkout.list(["ls-files", "-v", "-z"]).filter { $0.first == "S" || $0.first?.isLowercase == true }.map { String($0.dropFirst(2)) }
            .filter { (try? FileManager.default.attributesOfItem(atPath: checkout.folder + "/" + $0)[.type] as? FileAttributeType) == .typeRegular }
        guard !flagged.isEmpty else { return }
        // "100644 <hash> 0<TAB>path"
        let recorded = try await checkout.list(["ls-files", "--stage", "-z"]).reduce(into: [String: String]()) { recorded, line in
            let parts = line.split(separator: "\t", maxSplits: 1), facts = parts[0].split(separator: " ")
            if parts.count == 2, facts.count == 3 { recorded[String(parts[1])] = String(facts[1]) }
        }
        for path in flagged {
            guard try await checkout.text(["hash-object", "--", path]) != recorded[path] else { continue }
            throw HostError("\(name) has changes in “\(path)” that git was told to ignore. Copy them somewhere else or undo them first.")
        }
    }

    /// Refuses if another repository inside the folder has work that is nowhere else: a submodule, a clone
    /// in a folder git ignores, or a worktree of its own. Returns whether there are submodules.
    private func checkRepositories(inside checkout: Git, _ worktrees: [GitWorktreeEntry], _ name: String) async throws -> Bool {
        let top = checkout.folder.realPath + "/"
        if let inner = worktrees.first(where: { ($0.path.realPath + "/").hasPrefix(top) && $0.path.realPath + "/" != top && FileManager.default.fileExists(atPath: $0.path) }) {
            throw HostError("Another worktree, “\(inner.path.realPath.dropFirst(top.count))”, is inside \(name). Remove that one first.")
        }
        for inner in try await checkout.repositoriesInside() {
            let shown = "“\(inner.path.realPath.dropFirst(top.count))” inside \(name)"
            switch inner.work {
            case .files: throw HostError("\(shown) has changes that aren’t committed. Commit or discard them first.")
            case .commits: throw HostError("\(shown) has work that isn’t pushed anywhere. Push it first.")
            case nil: break
            }
        }
        return try await checkout.list(["ls-files", "--stage", "-z"]).contains { $0.hasPrefix("160000 ") && FileManager.default.fileExists(atPath: checkout.folder + "/" + ($0.split(separator: "\t", maxSplits: 1).last ?? "") + "/.git") }
    }

    /// Commits made without a branch are known only to this worktree's own log. Gives those that were left
    /// behind by switching away a branch, and returns the names. Commits an amend or rebase replaced are not work.
    private func saveDetachedCommits(of checkout: Git) async throws -> [String] {
        guard let log = try? await checkout.text(["log", "--walk-reflogs", "--format=%H %gs", "HEAD"]) else { return [] }
        let entries = log.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1) }
        var left: [String] = []
        let saved = ["--all"] + (await memory.pushed(in: checkout.sharedFolder(), checkout))
        // Newest first, so what a checkout left is in the entry after it.
        for (entry, before) in zip(entries, entries.dropFirst()) where entry.count == 2 && entry[1].hasPrefix("checkout: moving from ") {
            let sha = String(before[0])
            guard try await checkout.countCommits(on: sha, notOn: saved) > 0 else { continue }
            let branch = "\(Self.branchPrefix)kept-\(sha.prefix(8))"
            let made = try await checkout.change(["branch", "--no-track", branch, sha], timeout: .seconds(60))
            guard made.succeeded else { throw HostError("Commit \(sha.prefix(8)) is on no branch, and Git couldn’t make one for it.\(made.output.asDetail)") }
            left.append(branch)
        }
        return left
    }

    /// Whether the branch's work is in the default branch, here or on origin.
    private func isMerged(_ ref: String, into base: GitBase?, in main: Git) async -> Bool {
        guard let base else { return false }
        let saved = [base.ref] + (await main.existing(["refs/heads/" + base.name]))
        if (try? await main.countCommits(on: ref, notOn: saved)) == 0 { return true }
        return await isSquashed(ref, into: base.ref, in: main)
    }

    /// Whether a squash or rebase already brought the branch's work to `base` under other commits.
    func isSquashed(_ ref: String, into base: String, in main: Git) async -> Bool {
        guard let fork = try? await main.text(["merge-base", base, ref]),
              let tree = try? await main.text(["rev-parse", ref + "^{tree}"]),
              tree != (try? await main.text(["rev-parse", fork + "^{tree}"])) else { return false }
        // Merging would change nothing...
        // The repository's own merge drivers are left out, because one may drop what the branch did.
        if let nothing = try? await main.text(["hash-object", "-t", "tree", "/dev/null"]),
           let merged = try? await main.text(["--attr-source=" + nothing, "merge-tree", "--write-tree", "--no-messages", base, ref]),
           merged == (try? await main.text(["rev-parse", base + "^{tree}"])) { return true }
        // ...or `base` has one commit with exactly this change, even if later ones touched it again.
        // `git cherry` would find it faster, but takes a change in spaces alone for no change at all.
        let plain = ["--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", "--binary", "--full-index", "--unified=3", "--src-prefix=a/", "--dst-prefix=b/"]
        guard let change = try? await main.data(["diff"] + plain + [fork, ref]), let files = try? await main.list(["diff", "--name-only", "--no-renames", "-z", fork, ref]),
              let commits = try? await main.text(["rev-list", "--no-merges", "--max-count=300", "\(fork)..\(base)", "--"] + files.map { ":(top,literal)" + $0 }) else { return false }
        for commit in commits.split(separator: "\n") {
            guard let other = try? await main.data(["diff"] + plain + ["\(commit)^", String(commit)]) else { continue }
            if Self.withoutPlaces(other) == Self.withoutPlaces(change) { return true }
        }
        return false
    }

    /// A diff without line numbers and object names, which differ when other work came in between.
    private static func withoutPlaces(_ diff: Data) -> [Data.SubSequence] {
        diff.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).compactMap { line in
            if line.starts(with: Data("@@ ".utf8)) { return Data("@@".utf8)[...] }
            return line.starts(with: Data("index ".utf8)) ? nil : line
        }
    }
}

/// Keeps work on one repository's worktrees apart. Git reads the records of every worktree while adding
/// one, and fails if it meets another that is only half made. Fetches trip over each other as well.
actor GitTurns {
    private var last: [String: Task<Void, Never>] = [:]
    private var fetching: [String: Task<String?, Never>] = [:]

    /// Does `work` once everything asked for earlier in the same repository is over.
    func take<T: Sendable>(_ git: Git, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last[git.folder]
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await work()
        }
        last[git.folder] = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Brings origin's branches up to date. Returns what went wrong, if anything did.
    /// Agents that start together share one fetch.
    func fetch(_ git: Git) async -> String? {
        if let task = fetching[git.folder] { return await task.value }
        let task = Task { await Self.fetchOrigin(git, in: self) }
        fetching[git.folder] = task
        defer { fetching[git.folder] = nil }
        return await task.value
    }

    private static func fetchOrigin(_ git: Git, in turns: GitTurns) async -> String? {
        guard await git.remoteURL() != nil else { return nil }
        do {
            let result = try await turns.take(git) {
                try await git.change(["fetch", "--no-write-fetch-head", "--no-recurse-submodules", "origin"], timeout: .seconds(120))
            }
            guard result.succeeded else { return "Couldn’t fetch from origin.\(result.output.asDetail)" }
            // The default branch may have another name by now. Git notes it when cloning and never looks again.
            if !(await git.existing(["refs/remotes/origin/HEAD"])).isEmpty {
                _ = try? await git.change(["remote", "set-head", "origin", "--auto"], timeout: .seconds(60))
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
#endif
