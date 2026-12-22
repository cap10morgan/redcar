#if os(macOS)
import Foundation
import RedcarModel

extension GitWorker {
    public func searchFiles(in folder: String, query: String) async throws -> [String] {
        FileRanking.best(try await fileLists.files(in: git(folder)), for: query, limit: 50)
    }
}

/// Keeps a folder's file list for a moment, because completion asks again with every letter typed.
actor FileLists {
    private var recent: [String: (date: ContinuousClock.Instant, list: Task<[RankedFile], any Error>)] = [:]

    func files(in git: Git) async throws -> [RankedFile] {
        recent = recent.filter { ContinuousClock.now - $0.value.date < .seconds(5) }
        let task = recent[git.folder]?.list ?? Task { try await Self.load(git) }
        if recent[git.folder] == nil { recent[git.folder] = (.now, task) }
        do {
            return try await task.value
        } catch {
            recent[git.folder] = nil
            throw error
        }
    }

    private static func load(_ git: Git) async throws -> [RankedFile] {
        guard try await git.topLevel() != nil else { return walk(git.folder).map(RankedFile.init) }
        async let listed = git.list(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--deduplicate"])
        async let deleted = git.list(["ls-files", "-z", "--deleted"])
        let gone = Set(try await deleted)
        return try await listed.filter { !gone.contains($0) && !$0.hasSuffix("/") }.map(RankedFile.init)
    }

    /// Level by level, so that a huge folder still gives the files nearest the top.
    static func walk(_ root: String, limit: Int = 20_000) -> [String] {
        let skipped: Set<String> = ["node_modules", "Library", "DerivedData", "Pods", "venv", "__pycache__"]
        let start = ContinuousClock.now
        var found: [String] = []
        var folders = [""][...]
        while let folder = folders.popFirst(), found.count < limit, ContinuousClock.now - start < .seconds(2) {
            let url = URL(filePath: root + "/" + folder, directoryHint: .isDirectory)
            let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: .skipsHiddenFiles)) ?? []
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = item.lastPathComponent
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                // Links are neither, so this can't go round in circles.
                if values?.isDirectory == true {
                    if !skipped.contains(name) { folders.append(folder + name + "/") }
                } else if values?.isRegularFile == true {
                    found.append(folder + name)
                }
            }
        }
        return Array(found.prefix(limit))
    }
}

/// A path prepared for matching.
struct RankedFile: Sendable {
    var path: String
    /// Lowercase bytes. Comparing `Character`s would be too slow for a large repository.
    var bytes: [UInt8]
    var nameStart: Int

    init(_ path: String) {
        self.path = path
        bytes = Self.fold(path)
        nameStart = (bytes.lastIndex(of: UInt8(ascii: "/")) ?? -1) + 1
    }

    static func fold(_ text: String) -> [UInt8] {
        Array(text.precomposedStringWithCanonicalMapping.lowercased().utf8)
    }
}

enum FileRanking {
    static func best(_ files: [RankedFile], for query: String, limit: Int) -> [String] {
        let wanted = RankedFile.fold(query).filter { $0 != UInt8(ascii: " ") }
        guard !wanted.isEmpty else {
            return files.sorted { (depth($0), $0.path) < (depth($1), $1.path) }.prefix(limit).map(\.path)
        }
        return files.compactMap { file in score(file, wanted).map { (file: file, score: $0) } }
            .sorted { ($1.score, $0.file.bytes.count, $0.file.path) < ($0.score, $1.file.bytes.count, $1.file.path) }
            .prefix(limit).map(\.file.path)
    }

    private static func depth(_ file: RankedFile) -> Int { file.bytes.count { $0 == UInt8(ascii: "/") } }

    /// Higher is better. Nil if the letters don't all appear in order.
    static func score(_ file: RankedFile, _ wanted: [UInt8]) -> Int? {
        let name = file.bytes[file.nameStart...]
        if name.elementsEqual(wanted) { return 10_000 }
        if name.starts(with: wanted) { return 9_000 }
        if let start = find(wanted, in: name) { return isWordStart(start, file) ? 8_000 : 7_000 }
        if let start = find(wanted, in: file.bytes[...]) { return isWordStart(start, file) ? 6_000 : 5_000 }
        // Letters scattered through the name beat letters scattered through the whole path.
        if let score = scattered(wanted, in: name, of: file) { return 2_000 + score }
        return scattered(wanted, in: file.bytes[...], of: file)
    }

    private static func find(_ wanted: [UInt8], in text: ArraySlice<UInt8>) -> Int? {
        guard let first = wanted.first, text.count >= wanted.count else { return nil }
        var found: Int?
        for start in text.startIndex...(text.endIndex - wanted.count) where text[start] == first && text[start...].starts(with: wanted) {
            if isBoundary(text, start) { return start }
            found = found ?? start
        }
        return found
    }

    /// Rewards letters that follow each other or start a word.
    private static func scattered(_ wanted: [UInt8], in text: ArraySlice<UInt8>, of file: RankedFile) -> Int? {
        var score = 0, position = text.startIndex, previous = -2
        for letter in wanted {
            guard let found = text[position...].firstIndex(of: letter) else { return nil }
            score += found == previous + 1 ? 8 : isWordStart(found, file) ? 6 : 1
            previous = found
            position = found + 1
        }
        return score
    }

    private static func isWordStart(_ index: Int, _ file: RankedFile) -> Bool { isBoundary(file.bytes[...], index) }

    private static func isBoundary(_ text: ArraySlice<UInt8>, _ index: Int) -> Bool {
        guard index > text.startIndex else { return true }
        return switch text[index - 1] {
        case UInt8(ascii: "/"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: " "): true
        default: false
        }
    }
}
#endif
