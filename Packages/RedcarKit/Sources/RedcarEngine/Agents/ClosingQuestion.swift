#if os(macOS)
import Foundation

/// Decides whether a finished turn left the reader with something to answer.
///
/// Only the end of the message counts, because a question further up has usually been answered below
/// it. The rule, on the last paragraph of prose (with a list or code block after it, if any):
///
/// 1. Its last sentence is a question, and isn't a pleasantry ("Anything else?") or rhetorical; or
/// 2. an earlier sentence in it asks the reader directly ("Which do you prefer? I'd pick A."),
///    and the next words don't answer it; or
/// 3. it asks for a choice without a question mark ("Let me know which one you want."); or
/// 4. it offers what comes after it ("Do you want me to:").
///
/// Code, quotations, headings and tables never ask anything. When unsure it says no: the agent then shows as
/// finished and unread, so nothing is lost.
enum ClosingQuestion {
    /// Whether two of them end in the same words, whatever was said before.
    static func isSame(_ one: String, _ other: String) -> Bool {
        func last(_ text: String) -> String {
            let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return words.split(separator: /[.!?:]\s+/).last.map(String.init) ?? words
        }
        return last(one) == last(other)
    }

    /// The question as the user should see it, with the choices or the code it is about after it. Nil if there is none.
    static func find(in markdown: String) -> String? {
        // Only the end matters, and a very long message must not hold up the app.
        var text = markdown[...]
        if text.utf8.count > 8000 {
            text = text.suffix(6000)
            text = text.firstIndex(of: "\n").map { text[$0...] } ?? ""
        }
        var blocks = self.blocks(of: String(text))
        while let last = blocks.last, last.kind == .rule { blocks.removeLast() }

        // "Which one should I do?" is often followed by the choices.
        var trailing: [Block] = []
        while let last = blocks.last, last.kind == .list || last.kind == .code, trailing.count < 2 {
            trailing.insert(blocks.removeLast(), at: 0)
        }
        if !trailing.isEmpty, let lead = blocks.last, lead.kind == .prose, isOffering(lead.lines.joined(separator: "\n")) {
            return whole(lead, trailing)
        }
        if let item = trailing.last, item.kind == .list, let line = item.lines.last, isAsking(line, strictly: true) {
            return plain(line)
        }
        guard let paragraph = blocks.last, paragraph.kind == .prose else { return nil }
        // A question before a list may just be its heading ("What changed?"), so be stricter there.
        guard isAsking(paragraph.lines.joined(separator: "\n").trimmed, strictly: !trailing.isEmpty) else { return nil }
        return whole(paragraph, trailing)
    }

    private static func whole(_ question: Block, _ trailing: [Block]) -> String {
        ([question] + trailing).map { $0.lines.joined(separator: "\n").trimmingCharacters(in: .newlines) }.joined(separator: "\n\n").trimmed
    }

    // MARK: Sentences

    private static func isAsking(_ paragraph: String, strictly: Bool) -> Bool {
        let sentences = sentences(of: plain(paragraph))
        guard let last = sentences.last else { return false }
        for (i, sentence) in sentences.enumerated() where isQuestion(sentence) {
            if isPleasantry(sentence) || isRhetorical(sentence) { continue }
            let next = i + 1 < sentences.count ? sentences[i + 1] : nil
            if next == nil, !strictly { return true }
            if let next, answersItself(next) { continue }
            if sentences.count - i <= 4, asksReader(sentence) { return true }
        }
        return last.lowercased().contains(/^(please|just)?\s*(let me know|tell me|say|confirm|choose|pick|decide|advise)\s+(which|whether|what|how|one of|between|an option)\b/)
    }

    private static func isQuestion(_ sentence: String) -> Bool {
        sentence.trimmingCharacters(in: CharacterSet(charactersIn: " *_)\"'”’`").union(.symbols)).hasSuffix("?")
    }

    /// It speaks to the reader, or offers to do something.
    private static func asksReader(_ sentence: String) -> Bool {
        sentence.lowercased().contains(/\b(you|your|yours|should i|shall i|shall we|should we|may i|can i|could i|do i|want me|ok to|okay to|ready to|proceed|go ahead|which (one|option|approach|of))\b/)
    }

    /// The first half of a question whose choices are in the list below it.
    private static func isOffering(_ paragraph: String) -> Bool {
        sentences(of: plain(paragraph)).last?.lowercased().contains(/^(so |now |next, )?(do you want|would you like|would you prefer|do you prefer|should i|should we|shall i|shall we|may i|want me)\b.*:$/) == true
    }

    private static func isPleasantry(_ sentence: String) -> Bool {
        let text = sentence.lowercased()
        if text.contains(/\bany (other |more |further )?questions\b|\bmake(s)? sense\b/) { return true }
        guard let other = text.firstRange(of: /\b(anything|something) else\b/) else { return false }
        // As the last of several choices it is part of a real question.
        guard let or = text[..<other.lowerBound].ranges(of: /\bor\b/).last else { return true }
        return text[..<or.lowerBound].contains(/\banything\b|\bany (changes|edits|tweaks|thoughts|concerns|feedback)\b/)
    }

    private static func isRhetorical(_ sentence: String) -> Bool {
        let text = sentence.lowercased()
        return text.contains(/^(why not|who knows|so what|what could go wrong|guess what|remember)\b/)
            || text.contains(/\b(isn['’]t it|doesn['’]t it|aren['’]t they|right|no|huh)\?$/) && !asksReader(text)
            || text.contains(/^(did|do) you know\b/)
    }

    private static func answersItself(_ sentence: String) -> Bool {
        sentence.lowercased().contains(/^(yes|no|nope|because|probably|it turns out|the answer|not really|simple|well)\b/)
    }

    private static func sentences(of text: String) -> [String] {
        var found: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { sentence, _, _, _ in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty else { return }
            found.append(sentence)
        }
        return found
    }

    /// Without links' addresses, inline code, quoted words and emphasis, any of which may contain a "?".
    private static func plain(_ text: String) -> String {
        text.replacing(/\[([^\]]+)\]\([^)]*\)/) { $0.output.1 }
            .replacing(/https?:\/\/\S+/) { $0.output.hasSuffix("?") ? "link?" : "link" }
            .replacing(/`[^`\n]*`/, with: "code")
            .replacing(/“[^”\n]*”|"[^"\n]*"/, with: "quote")
            .replacing(/\*\*|__/, with: "")
            .replacing(/^\s*([-*+]|\d+[.)])\s+/, with: "")
    }

    // MARK: Blocks

    private struct Block {
        enum Kind { case prose, list, code, rule, other }
        var kind: Kind
        var lines: [String]
    }

    private static func blocks(of markdown: String) -> [Block] {
        var blocks: [Block] = []
        var fence: String?
        var isNew = true
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                blocks[blocks.count - 1].lines.append(line)
                if text.hasPrefix(open) { fence = nil; isNew = true }
                continue
            }
            if text.hasPrefix("```") || text.hasPrefix("~~~") {
                fence = String(text.prefix(3))
                blocks.append(Block(kind: .code, lines: [line]))
                continue
            }
            if text.isEmpty { isNew = true; continue }
            let kind = kind(of: text)
            if let last = blocks.last, last.kind == kind, !isNew || kind == .list {
                blocks[blocks.count - 1].lines.append(line)
            } else if let last = blocks.last, last.kind == .list, kind == .prose, !isNew || line.hasPrefix("  ") {
                // The rest of a list item.
                blocks[blocks.count - 1].lines.append(line)
            } else {
                blocks.append(Block(kind: kind, lines: [line]))
            }
            isNew = false
        }
        return blocks
    }

    private static func kind(of text: String) -> Block.Kind {
        if text.contains(/^([-*_]\s*){3,}$/) { return .rule }
        if text.contains(/^([-*+]|\d+[.)])\s/) { return .list }
        if text.hasPrefix("#") || text.hasPrefix(">") || text.hasPrefix("|") { return .other }
        return .prose
    }
}
#endif
