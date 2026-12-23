#if os(macOS)
import Foundation
import RedcarModel

/// `RepositoryKeeping` with git and `gh`, and whatever login the user's terminal has.
struct GitHubRepositories: RepositoryKeeping {
    /// Added to the user's own for every command.
    private let environment: [String: String]
    private let home: String
    private let list = Recent<[Repository]>()
    private let work = Recent<[String: [String]]>()

    init(environment: [String: String] = [:], home: String = NSHomeDirectory()) {
        // Names are on github.com, also for someone whose `gh` normally talks to a company's own GitHub.
        self.environment = environment.merging(["GH_HOST": "github.com"]) { _, new in new }
        self.home = home
    }

    private func gh(_ arguments: [String], in folder: String? = nil, input: Data? = nil, adding extra: [String: String] = [:], timeout: Duration = .seconds(20), late: any Error = CheckFailure("GitHub took too long to answer. Try again in a moment.", isOffline: true)) async throws -> Shell.Output {
        do {
            return try await Git.gh(arguments, in: folder, environment: environment.merging(extra) { _, new in new }, input: input, timeout: timeout)
        } catch let error as HostError {
            throw error == Shell.missing("gh") ? HostError(GitHubClient.notInstalled) : late
        }
    }

    // MARK: On this Mac

    /// Those in a folder named like the repository come first, and of these the last used. A second clone
    /// usually has a name of its own.
    func clones(in folders: [String]) async -> [LocalClone] {
        var paths = Set(folders.map(\.realPath)).sorted().flatMap(checkouts)[...]
        let found = await withTaskGroup(of: LocalClone.self) { group in
            func next() {
                guard let path = paths.popFirst() else { return }
                group.addTask {
                    // Naming the git folder keeps git from looking further up if this one is broken.
                    let addresses = await Git(folder: path, environment: environment).remoteAddresses(gitFolder: ".git")
                    return LocalClone(path: path, repositories: addresses.map(\.repository))
                }
            }
            for _ in 0..<8 { next() }
            var found: [LocalClone] = []
            for await clone in group {
                found.append(clone)
                next()
            }
            return found
        }
        return found.map { clone in
            let isNamedLikeIt = clone.repositories.first.map { ($0 as NSString).lastPathComponent.lowercased() } == (clone.path as NSString).lastPathComponent.lowercased()
            return (clone, isNamedLikeIt, Self.lastUse(of: clone.path))
        }
        .sorted { ($0.1 ? 1 : 0, $0.2, $1.0.path) > ($1.1 ? 1 : 0, $1.2, $0.0.path) }
        .map(\.0)
    }

    /// Folders with a git folder of their own. A worktree and a submodule have a file there instead.
    private func checkouts(in folder: String) -> [String] {
        // macOS asks the user as soon as Redcar looks into one of these. Neither does it follow links, which may lead there.
        let guarded = ["Desktop", "Documents", "Downloads", "Library"].map { home.realPath + "/" + $0 }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }.filter {
            !guarded.contains($0) && !Self.isTemporary($0) && Self.isFolder($0) && Self.isFolder($0 + "/.git")
        }
    }

    /// Not for a link to a folder.
    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func lastUse(of path: String) -> Date {
        ["index", "HEAD", "logs/HEAD"].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: "\(path)/.git/\($0)"))?[.modificationDate] as? Date
        }.max() ?? .distantPast
    }

    // MARK: On GitHub

    private struct Found: Decodable {
        var name: String
        var about: String?
        var isPrivate: Bool?
        var isArchived: Bool?
        var permissions: [String: Bool]?
        private enum CodingKeys: String, CodingKey { case name = "full_name", about = "description", isPrivate = "private", isArchived = "archived", permissions }

        var line: String { PromptTemplate.oneLine(about ?? "") }
    }

    func reachable() async throws -> [Repository] {
        try await list.value(for: .seconds(600)) {
            var found: [Repository] = []
            for page in 1...3 {
                let output = try await gh(["api", "user/repos?affiliation=owner,collaborator,organization_member&sort=pushed&direction=desc&per_page=100&page=\(page)"])
                guard output.succeeded else { throw Self.failure(output) }
                guard let entries = try? JSONDecoder().decode([PullRequestQuery.Lenient<Found>].self, from: output.stdout) else { throw Self.unreadable }
                found += entries.compactMap(\.value).filter { $0.isArchived != true && Place.isRepository($0.name) }.map { Repository(name: $0.name, about: $0.line) }
                if entries.count < 100 { break }
            }
            return found
        }
    }

    func facts(_ name: String) async throws -> RepositoryFacts {
        guard Place.isRepository(name) else { throw Self.badName(name) }
        // This follows renames.
        let output = try await gh(["api", "repos/\(name)"])
        guard output.succeeded else {
            throw output.errorText.contains("HTTP 404") ? Self.unknown(name) : Self.failure(output)
        }
        guard let found = try? JSONDecoder().decode(Found.self, from: output.stdout), Place.isRepository(found.name) else { throw Self.unreadable }
        // An owner has the role admin. Everyone can read a public repository, so `pull` says nothing.
        let hasRole = ["triage", "push", "maintain", "admin"].contains { found.permissions?[$0] == true }
        return RepositoryFacts(name: found.name, about: found.line, isTheUsers: found.isPrivate == true || hasRole)
    }

    /// Looks only where the user has repositories: "AB-12" is a ticket in many a stranger's project too.
    func mentioning(_ text: String) async -> [String: Int] {
        struct Answer: Decodable {
            struct Node: Decodable {
                struct Repository: Decodable { var nameWithOwner: String }
                var repository: Repository?
            }
            var search: PullRequestQuery.Nodes<Node>?
        }
        // Without quotation marks it can't leave its own and turn into more of the search.
        let words = PromptTemplate.oneLine(text.replacing(/["“”\\]/, with: " ")).prefix(100)
        guard words.contains(where: { $0.isLetter || $0.isNumber }), let reachable = try? await reachable() else { return [:] }
        var owners: [String] = []
        for owner in reachable.compactMap({ $0.name.split(separator: "/").first.map(String.init) }) where !owners.contains(owner) { owners.append(owner) }
        guard !owners.isEmpty else { return [:] }

        let search = "\"\(words)\" is:pr " + owners.prefix(20).map { "user:\($0)" }.joined(separator: " ")
        let github = GitHubClient(run: { try await gh($0, input: $1) })
        let response = try? await github.graphQL(Answer.self, "query($q: String!) { search(query: $q, type: ISSUE, first: 50) { nodes { ... on PullRequest { repository { nameWithOwner } } } } }", variables: ["q": search])
        let names = (response?.data?.search?.nodes ?? []).compactMap(\.value?.repository?.nameWithOwner).filter(Place.isRepository)
        return names.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    func recentWork() async -> [String: [String]] {
        struct Answer: Decodable {
            struct Node: Decodable {
                struct Repository: Decodable { var nameWithOwner: String }
                var title: String
                var repository: Repository
            }
            var search: PullRequestQuery.Nodes<Node>?
        }
        return (try? await work.value(for: .seconds(600)) {
            let github = GitHubClient(run: { try await gh($0, input: $1) })
            let response = try await github.graphQL(Answer.self, "query { search(query: \"involves:@me is:pr sort:updated-desc\", type: ISSUE, first: 100) { nodes { ... on PullRequest { title repository { nameWithOwner } } } } }", variables: [:])
            guard let nodes = response.data?.search?.nodes else { throw Self.unreadable }
            return nodes.compactMap(\.value).reduce(into: [:]) { $0[$1.repository.nameWithOwner, default: []].append(PromptTemplate.oneLine($1.title, limit: 120)) }
        }) ?? [:]
    }

    // MARK: Cloning

    func clone(_ name: String, into folder: String) async throws -> String {
        guard Place.isRepository(name) else { throw Self.badName(name) }
        let isNew = !FileManager.default.fileExists(atPath: folder)
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        } catch {
            throw HostError("Couldn’t make the folder “\(folder)” to clone into: \(error.localizedDescription)")
        }
        let folder = folder.realPath
        guard FileManager.default.isWritableFile(atPath: folder) else { throw HostError("Redcar isn’t allowed to put anything in “\(folder)”.") }
        Self.removeLeftovers(in: folder)

        let temporary = folder + "/" + Self.temporaryName + UUID().uuidString
        defer {
            // Gone already if all went well.
            try? FileManager.default.removeItem(atPath: temporary)
            if isNew { rmdir(folder) }
        }
        // A connection that stands still ends the clone long before the time is up.
        var extra = ["GIT_HTTP_LOW_SPEED_LIMIT": "1", "GIT_HTTP_LOW_SPEED_TIME": "120"]
        if await !hasOwnSSH(in: folder) { extra["GIT_SSH_COMMAND"] = "ssh -o ServerAliveInterval=15" }
        let output = try await gh(["repo", "clone", name, temporary, "--", "--no-recurse-submodules"], in: folder, adding: extra, timeout: .seconds(1800), late: HostError("It took longer than half an hour and was stopped."))
        guard output.succeeded else { throw Self.cloneFailure(output, name: name, temporary: temporary) }
        try Task.checkCancellation()
        return try Self.settle(temporary, name: name, in: folder)
    }

    /// Whether the user has told git how to call ssh. An include may do that for some folders only, and git
    /// can't say so before the clone is there.
    private func hasOwnSSH(in folder: String) async -> Bool {
        let values = await UserEnvironment.shared.values.merging(environment) { _, new in new }
        guard values["GIT_SSH_COMMAND"] == nil, values["GIT_SSH"] == nil else { return true }
        return (try? await Git(folder: folder, environment: environment).run(["config", "--get-regexp", #"^(core\.sshcommand|includeif\..*)$"#]))?.status != 1
    }

    /// Gives a finished clone the first name that is free. The system makes sure that it still is.
    private static func settle(_ temporary: String, name: String, in folder: String) throws -> String {
        let own = (name as NSString).lastPathComponent
        // A name with a dot in front means something to programs: Claude Code takes instructions from a ".claude" beside a project.
        for candidate in (own.hasPrefix(".") ? [] : [own]) + [name.replacing("/", with: "-")] + (2...99).map({ "\(own)-\($0)" }) {
            let path = folder + "/" + candidate
            if renamex_np(temporary, path, UInt32(RENAME_EXCL)) == 0 { return path }
            var problem = errno
            if problem == ENOTSUP {
                // Some disks can't promise it. At worst this takes the place of an empty folder.
                var info = stat()
                if lstat(path, &info) == 0 { continue }
                if rename(temporary, path) == 0 { return path }
                problem = errno
            }
            guard [EEXIST, ENOTEMPTY, ENOTDIR].contains(problem) else { throw HostError("Couldn’t put it in “\(folder)”: \(String(cString: strerror(problem)))") }
        }
        throw HostError("“\(folder)” has too many folders called \(own) already.")
    }

    private static let temporaryName = ".redcar-clone-"

    private static func isTemporary(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix(temporaryName) && UUID(uuidString: String(name.dropFirst(temporaryName.count))) != nil
    }

    /// What a crash left behind. A clone never takes a day, so nobody is at work in these, not even another Redcar.
    private static func removeLeftovers(in folder: String) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = folder + "/" + name
            guard isTemporary(path), isFolder(path),
                  let made = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date, made < .now - 86_400 else { continue }
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    // MARK: What went wrong

    private static let unreadable = HostError("GitHub’s answer couldn’t be read. Try again in a moment.")

    private static func badName(_ name: String) -> HostError { HostError("“\(PromptTemplate.oneLine(name, limit: 100))” isn’t the name of a GitHub repository. It looks like owner/name.") }

    private static func unknown(_ name: String) -> HostError { HostError("There is no repository \(name) on GitHub, or your account can’t see it.") }

    private static func failure(_ output: Shell.Output) -> any Error {
        let failure = GitHubClient.failure(output.errorText, status: output.status)
        // Whatever GitHub answered, it was reached.
        if failure.isOffline, output.errorText.contains("HTTP 4") {
            return HostError("GitHub said no: \(PromptTemplate.oneLine(output.errorText.tidiedOutput.replacing(/^gh:\s/, with: ""), limit: 200))")
        }
        let words = failure.message.replacing("Redcar will keep trying.", with: "Try again in a moment.").replacing("Redcar will try again soon.", with: "Try again later.")
        return failure.isOffline ? CheckFailure(words, isOffline: true) : HostError(words)
    }

    private static func cloneFailure(_ output: Shell.Output, name: String, temporary: String) -> any Error {
        let text = output.errorText.tidiedOutput.replacing(temporary, with: "the new folder")
        func mentions(_ words: String...) -> Bool { words.contains { text.localizedCaseInsensitiveContains($0) } }
        if mentions("Could not resolve to a Repository", "Repository not found") { return unknown(name) }
        let isOffline = mentions("error connecting to", "dial tcp", "Could not resolve host", "Failed to connect", "Operation timed out")
        if isOffline || !GitHubClient.failure(text, status: output.status).isOffline { return failure(output) }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Cloning into") && !$0.hasPrefix("failed to run git") && !$0.hasPrefix("Warning:") }
        // Git only knows that ssh failed. Why is what ssh said before that.
        let fromSSH = lines.firstIndex { $0.hasSuffix("Could not read from remote repository.") }.flatMap { $0 > 0 ? lines[0] : nil }
        let reason = fromSSH ?? lines.first { $0.contains(/(fatal|error|denied|failed|not found|unable|cannot)/.ignoresCase()) } ?? lines.last ?? "gh ended with exit code \(output.status)."
        return HostError("The reason given: \(PromptTemplate.oneLine(reason.replacing(/^(fatal|error):\s/, with: ""), limit: 200))")
    }
}

/// Keeps what was loaded for a while. Whoever asks while it is loading waits for the same answer.
private actor Recent<Value: Sendable> {
    private var kept: (value: Value, until: ContinuousClock.Instant)?
    private var loading: Task<Value, any Error>?

    func value(for time: Duration, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let kept, ContinuousClock.now < kept.until { return kept.value }
        let task = loading ?? Task {
            defer { loading = nil }
            let value = try await load()
            kept = (value, .now + time)
            return value
        }
        loading = task
        return try await task.value
    }
}
#endif
