import RedcarModel

/// What this device has of a conversation on another Mac. The newest part comes first, and nothing that
/// arrived has to come again, however often the connection breaks.
struct TranscriptCopy {
    /// One thing to ask for.
    struct Step: Equatable {
        /// Nil the first time.
        var since: TranscriptMark?
        var before: Int?
        var isNews = false
        fileprivate var pass = 0
    }

    private var entries: [Int: TranscriptItem] = [:]
    /// Everything that changed up to here has arrived, except before `rest`.
    private var mark: TranscriptMark?
    private var rest = 0

    /// Things may have changed since `mark`.
    private var wantsNews = false
    private var pass = 0
    private var news: (mark: TranscriptMark, rest: Int, places: Set<Int>)?

    var items: [TranscriptItem] { entries.sorted { $0.key < $1.key }.map(\.value) }

    /// Updates may have been missed, so ask what is new before going on.
    mutating func mayBeBehind() {
        wantsNews = true
        news = nil
        pass += 1
    }

    /// Nil once everything is here.
    var next: Step? {
        guard let mark else { return Step(pass: pass) }
        if wantsNews { return Step(since: mark, before: news?.rest, isNews: true, pass: pass) }
        return rest > 0 ? Step(since: mark.beginning, before: rest, pass: pass) : nil
    }

    /// Takes in the answer to `step`. Returns what can be shown before the whole is here.
    mutating func take(_ part: TranscriptPart, for step: Step) -> [TranscriptItem] {
        if mark?.run != part.mark.run {
            // The first part ever, or the host counts anew and has sent the newest entries.
            entries = [:]
            mark = part.mark
            rest = part.rest
            wantsNews = step.pass != pass
            news = nil
            add(part)
            return part.entries.map(\.item)
        }
        add(part)
        guard step.isNews else {
            if step.before == rest { rest = part.rest }
            return []
        }
        guard step.pass == pass else { return [] }
        let places = (news?.places ?? []).union(part.entries.map(\.place)), first = news?.mark ?? part.mark
        guard part.rest == 0 else {
            news = (first, part.rest, places)
            return []
        }
        mark = first
        wantsNews = false
        news = nil
        return places.sorted().compactMap { entries[$0] }
    }

    private mutating func add(_ part: TranscriptPart) {
        for entry in part.entries { entries[entry.place] = entry.item }
    }
}
