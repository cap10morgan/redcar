#if os(macOS)
import Foundation

/// What a project says about itself.
enum Readme {
    /// The first words of the folder's README, without its headings' marks, badges and pictures. Empty if there is none.
    static func beginning(in folder: String, limit: Int = 400) -> String {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.lowercased().hasPrefix("readme") }
        // README.md before README.de.md.
        guard let name = names.min(by: { ($0.count, $0) < ($1.count, $1) }), let text = start(of: "\(folder)/\(name)") else { return "" }
        let words = text.replacing(/<!--.*?-->/.dotMatchesNewlines(), with: " ").replacing(/!\[[^\]]*\]\([^)]*\)/, with: " ")
            .replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }.replacing(/<[^>\n]*>/, with: " ")
            .split(whereSeparator: \.isNewline).map { $0.drop { "#=>*- \t`|".contains($0) } }.filter { $0.contains(where: \.isLetter) }
        return PromptTemplate.oneLine(words.joined(separator: " "), limit: limit)
    }

    /// Never through a link: someone's repository could have one to a file that is none of its business.
    private static func start(of path: String) -> String? {
        let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let data = try? handle.read(upToCount: 6000) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
