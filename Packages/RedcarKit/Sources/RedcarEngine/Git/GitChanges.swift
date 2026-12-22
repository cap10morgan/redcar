#if os(macOS)
import Foundation
import RedcarModel

extension GitWorker {
    public func changeCount(at path: String) async -> Agent.ChangeCount? {
        guard let git = try? await checkout(path), let found = try? await git.changedFiles(.branch, withDiffs: false) else { return nil }
        return Agent.ChangeCount(files: found.total, added: found.files.reduce(0) { $0 + $1.added }, removed: found.files.reduce(0) { $0 + $1.removed })
    }

    public func changes(at path: String, scope: Changes.Scope) async throws -> Changes {
        guard FileManager.default.fileExists(atPath: path) else { return Changes(note: "This folder no longer exists") }
        let git = git(path)
        guard let top = try await git.topLevel() else { return Changes(note: "Not a git repository") }
        let found = try await git.at(top).changedFiles(scope, withDiffs: true)
        let isCut = found.total > found.files.count
        return Changes(base: found.base, files: found.files, note: isCut ? "Showing \(found.files.count.formatted()) of \(found.total.formatted()) changed files" : nil)
    }
}

/// What is worth sending to a screen, which may be a phone's.
private enum Limit {
    static let files = 2_000
    /// Changed lines in one file.
    static let lines = 5_000
    /// A larger file isn't compared, because one line of it can be all of it.
    static let fileBytes = 3_000_000
    static let diffBytes = 400_000
    static let allDiffBytes = 4_000_000
}

struct ChangedFiles {
    var base: String
    var files: [Changes.File]
    /// Including those over the limit.
    var total: Int
}

extension Git {
    /// Everything in the checkout that differs from where the branch left its base, or from the last commit.
    func changedFiles(_ scope: Changes.Scope, withDiffs: Bool) async throws -> ChangedFiles {
        let (name, revision) = try await comparison(scope)
        let output = try await data(Self.diff + ["--raw", "--numstat", "-z", "--no-abbrev", revision, "--"])
        let tracked = TrackedChange.parse(output)
        let untracked = try await list(["ls-files", "-z", "--others", "--exclude-standard"])

        let shown = Array(tracked.prefix(Limit.files))
        var diffs = withDiffs ? try await patches(shown, since: revision) : [:]
        var files = shown.map { change in
            Changes.File(path: change.path, status: change.status, added: change.added, removed: change.removed, diff: diffs.removeValue(forKey: change.path))
        }
        let places = Dictionary(files.indices.map { (files[$0].path, $0) }) { first, _ in first }
        var budget = Limit.allDiffBytes - files.reduce(0) { $0 + ($1.diff?.utf8.count ?? 0) }
        var total = tracked.count
        for path in untracked {
            if let place = places[path] {
                // Git was told to forget the file, but it is still here: one entry, replaced as a whole.
                let new = UntrackedFile(path, in: folder, withDiff: withDiffs)
                files[place].status = .modified
                files[place].added += new.added
                if let old = files[place].diff, let diff = new.diff { files[place].diff = old + "\n" + diff } else { files[place].diff = nil }
                continue
            }
            total += 1
            guard files.count < Limit.files else { continue }
            let new = UntrackedFile(path, in: folder, withDiff: withDiffs && budget > 0)
            budget -= new.diff?.utf8.count ?? 0
            files.append(Changes.File(path: path, status: .added, added: new.added, removed: 0, diff: new.diff))
        }
        return ChangedFiles(base: name, files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, total: total)
    }

    /// `git diff` with every setting that could change its format pinned.
    private static let diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--default-prefix", "--no-relative", "--find-renames", "--submodule=short", "--unified=3", "--inter-hunk-context=0", "-O/dev/null"]

    private func comparison(_ scope: Changes.Scope) async throws -> (name: String, revision: String) {
        guard await commit("HEAD") != nil else {
            return ("an empty project", try await text(["hash-object", "-t", "tree", "/dev/null"]))
        }
        guard scope == .branch, let base = await base() else { return ("the last commit", "HEAD") }
        return (base.name, (try? await text(["merge-base", base.ref, "HEAD"])) ?? base.ref)
    }

    /// Diffs by path, without those that are binary or too large.
    private func patches(_ changes: [TrackedChange], since revision: String) async throws -> [String: String] {
        let sizes = await blobSizes(changes.map(\.oldBlob))
        let wanted = changes.filter { change in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder + "/" + change.path)[.size] as? Int) ?? 0
            return !change.isBinary && change.added + change.removed <= Limit.lines && max(size, sizes[change.oldBlob] ?? 0) <= Limit.fileBytes
        }
        guard !wanted.isEmpty else { return [:] }
        // Naming the files is only needed to leave some out. macOS limits how long a command can be.
        var paths: [String] = []
        if wanted.count < changes.count || changes.count == Limit.files {
            var length = 0
            for path in wanted.lazy.flatMap({ [$0.oldPath, $0.path].compactMap(\.self) }) {
                length += path.utf8.count + 1
                guard length < 200_000 else { break }
                paths.append(path)
            }
        }
        let output = try await data(["--literal-pathspecs"] + Self.diff + ["--patch", revision, "--"] + paths)
        var budget = Limit.allDiffBytes
        return PatchText.split(output).filter { _, diff in
            guard diff.utf8.count <= Limit.diffBytes, diff.utf8.count <= budget else { return false }
            budget -= diff.utf8.count
            return true
        }
    }

    private func blobSizes(_ blobs: [String]) async -> [String: Int] {
        let output = try? await data(["cat-file", "--batch-check=%(objectname) %(objectsize)"], input: Data(blobs.map { $0 + "\n" }.joined().utf8))
        return String(decoding: output ?? Data(), as: UTF8.self).split(separator: "\n").reduce(into: [:]) { sizes, line in
            let parts = line.split(separator: " ")
            if parts.count == 2, let size = Int(parts[1]) { sizes[String(parts[0])] = size }
        }
    }
}

/// One file in `git diff --raw --numstat -z`.
struct TrackedChange {
    var path: String
    var oldPath: String?
    var oldBlob: String
    var status: Changes.File.Status
    var added = 0
    var removed = 0
    var isBinary = false

    static func parse(_ output: Data) -> [TrackedChange] {
        var fields = output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }[...]
        var changes: [TrackedChange] = []
        var places: [String: Int] = [:]
        while let field = fields.popFirst() {
            if field.hasPrefix(":") {
                // :100644 100644 <old blob> <new blob> R090 NUL old path NUL new path
                let parts = field.split(separator: " ")
                guard parts.count == 5, let letter = parts[4].first, var path = fields.popFirst() else { continue }
                var oldPath: String?
                if letter == "R" || letter == "C", let newPath = fields.popFirst() { (oldPath, path) = (path, newPath) }
                // An unresolved conflict can be listed twice.
                guard places[path] == nil else { continue }
                places[path] = changes.count
                let status: Changes.File.Status = switch letter {
                case "A", "C": .added
                case "D": .deleted
                case "R": .renamed
                default: .modified
                }
                changes.append(TrackedChange(path: path, oldPath: oldPath, oldBlob: String(parts[2]), status: status))
            } else {
                // 3 TAB 1 TAB path, or for a rename 3 TAB 1 TAB NUL old path NUL new path
                let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { continue }
                var path = String(parts[2])
                if path.isEmpty {
                    _ = fields.popFirst()
                    path = fields.popFirst() ?? ""
                }
                guard let place = places[path] else { continue }
                changes[place].added = Int(parts[0]) ?? 0
                changes[place].removed = Int(parts[1]) ?? 0
                changes[place].isBinary = parts[0] == "-"
            }
        }
        return changes
    }
}

/// Takes `git diff --patch` apart.
enum PatchText {
    /// Hunks by the file's path as it is now. The lines naming the file are left out, and so are binary files.
    static func split(_ output: Data) -> [String: String] {
        var result: [String: String] = [:]
        var section: [Data.SubSequence] = []
        func finish() {
            guard let path = path(section) else { return }
            let body: ArraySlice<Data.SubSequence>
            if let hunk = section.firstIndex(where: { $0.starts(with: Data("@@".utf8)) }) {
                body = section[hunk...]
            } else if section.contains(where: { $0.starts(with: Data("Binary files ".utf8)) }) {
                return
            } else {
                body = section.filter { $0.starts(with: Data("old mode".utf8)) || $0.starts(with: Data("new mode".utf8)) }[...]
            }
            let text = body.map { String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self) }.joined(separator: "\n")
            // A file replaced by a link, or the other way round, comes in two parts.
            result[path] = result[path].map { $0 + "\n" + text } ?? text
        }
        // Lines inside a hunk always start with a space, +, - or \, so this can only be a header.
        let start = Data("diff --git ".utf8)
        var lines = output.split(separator: 10, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        for line in lines {
            if line.starts(with: start) {
                finish()
                section = []
            }
            section.append(line)
        }
        finish()
        return result
    }

    private static func path(_ section: [Data.SubSequence]) -> String? {
        for line in section.prefix(8) where line.starts(with: Data("rename to ".utf8)) {
            return unquote(line.dropFirst("rename to ".utf8.count))
        }
        // Without a rename both halves of `diff --git a/name b/name` are the same length, whatever is in the name.
        guard let names = section.first?.dropFirst("diff --git ".utf8.count), names.count >= 5 else { return nil }
        let name = unquote(names.suffix((names.count - 1) / 2))
        return name.hasPrefix("b/") ? String(name.dropFirst(2)) : nil
    }

    /// Git writes names with quotes, tabs or newlines in them as C strings.
    static func unquote(_ name: Data.SubSequence) -> String {
        guard name.count >= 2, name.first == UInt8(ascii: "\""), name.last == UInt8(ascii: "\"") else { return String(decoding: name, as: UTF8.self) }
        var rest = name.dropFirst().dropLast()
        var bytes: [UInt8] = []
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "\\"), let escaped = rest.popFirst() else {
                bytes.append(byte)
                continue
            }
            switch escaped {
            case UInt8(ascii: "a"): bytes.append(7)
            case UInt8(ascii: "b"): bytes.append(8)
            case UInt8(ascii: "t"): bytes.append(9)
            case UInt8(ascii: "n"): bytes.append(10)
            case UInt8(ascii: "v"): bytes.append(11)
            case UInt8(ascii: "f"): bytes.append(12)
            case UInt8(ascii: "r"): bytes.append(13)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                let digits = [escaped] + rest.prefix(2)
                rest = rest.dropFirst(2)
                bytes.append(UInt8(String(decoding: digits, as: UTF8.self), radix: 8) ?? UInt8(ascii: "?"))
            default: bytes.append(escaped)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A file git doesn't know yet, shown as if it had been added.
private struct UntrackedFile {
    var added = 0
    var diff: String?

    init(_ path: String, in folder: String, withDiff: Bool) {
        let full = folder + "/" + path
        let attributes = try? FileManager.default.attributesOfItem(atPath: full)
        let content: Data
        switch attributes?[.type] as? FileAttributeType {
        case .typeSymbolicLink?:
            content = Data(((try? FileManager.default.destinationOfSymbolicLink(atPath: full)) ?? "").utf8)
        case .typeRegular?:
            guard let size = attributes?[.size] as? Int, size <= Limit.fileBytes, let data = try? Data(contentsOf: URL(filePath: full)) else { return }
            content = data
        default:
            // A nested repository, or something like a socket that mustn't be opened.
            return
        }
        // The same test git uses for binary files.
        guard !content.prefix(8_000).contains(0) else { return }
        guard !content.isEmpty else {
            diff = ""
            return
        }
        let endsWithNewline = content.last == 10
        added = content.count { $0 == 10 } + (endsWithNewline ? 0 : 1)
        guard withDiff, added <= Limit.lines, content.count <= Limit.diffBytes else { return }
        let lines = (endsWithNewline ? content.dropLast() : content).split(separator: 10, omittingEmptySubsequences: false)
            .map { "+" + String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self) }
        diff = (["@@ -0,0 +1\(added == 1 ? "" : ",\(added)") @@"] + lines + (endsWithNewline ? [] : ["\\ No newline at end of file"])).joined(separator: "\n")
    }
}
#endif
