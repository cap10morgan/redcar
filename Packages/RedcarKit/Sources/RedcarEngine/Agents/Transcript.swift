#if os(macOS)
import Foundation
import RedcarModel

/// One agent's conversation: on disk always, in memory while someone needs it.
@MainActor
final class Transcript {
    /// New or changed entries, at most about ten times a second while text streams in.
    var onChange: (([TranscriptItem]) -> Void)?

    private let disk: Disk
    private let path: String
    /// Nil while it is only on disk.
    private var items: [TranscriptItem]?
    /// Where each entry is, and at which revision it last changed. Kept when `items` aren't, so that a viewer who
    /// comes back needs only what is new. After a restart the counting begins anew.
    private var places: [String: Int] = [:]
    private var changed: [Int] = []
    private var revision = 0
    private var run = UUID()
    private var loading: Task<[TranscriptItem], Never>?
    /// Changed since `loading` began, so newer than what it will find.
    private var changedWhileLoading: [TranscriptItem] = []

    /// Text still being written: shown as it comes, saved every couple of seconds and when done.
    /// Kept apart from `items` so that adding a few letters doesn't copy all that came before.
    private struct Draft {
        var id: String
        var date: Date
        var text = ""
        var item: TranscriptItem { TranscriptItem(id: id, date: date, kind: .assistant(text: text)) }
    }

    private var drafts: [String: Draft] = [:]
    private var draftsToSend: Set<String> = []
    private var sendTask: Task<Void, Never>?
    private var lastDraftSave = ContinuousClock.now

    /// Tools still marked as running in the file from before this moment were cut off when Redcar quit.
    private let openedAt: Date

    init(disk: Disk, agent: Agent.ID, isNew: Bool, now: Date) {
        self.disk = disk
        openedAt = now
        path = "agents/\(agent.uuidString)/transcript.jsonl"
        if isNew { items = [] }
    }

    func all() async -> [TranscriptItem] {
        if let items {
            placeDrafts()
            return self.items ?? items
        }
        if loading == nil {
            changedWhileLoading = []
            loading = Task { [disk, path] in await disk.loadTranscript(path) }
        }
        guard let loading else { return [] }
        let loaded = await loading.value
        // Another caller may have finished the job while this one waited.
        if let items { return items }
        var all = loaded.map(endingCutOffTool)
        var found = Dictionary(all.enumerated().map { ($1.id, $0) }) { first, _ in first }
        for item in changedWhileLoading {
            if let place = found[item.id] {
                all[place] = item
            } else {
                found[item.id] = all.count
                all.append(item)
            }
        }
        if found != places {
            // Nobody has counted these yet, or text that was still being written came in another order.
            run = UUID()
            revision += 1
            places = found
            changed = Array(repeating: revision, count: all.count)
        }
        items = all
        placeDrafts()
        changedWhileLoading = []
        self.loading = nil
        return items ?? []
    }

    /// The newest entries that changed after `since`, up to `size` characters of them, and before the place
    /// `before` if an earlier part ended there.
    func part(since: TranscriptMark?, before: Int?, size: Int = 200_000) async -> TranscriptPart {
        let items = await all()
        let isSameRun = since?.run == run, seen = isSameRun ? since?.revision ?? 0 : 0
        var place = min(isSameRun ? before ?? items.count : items.count, items.count), entries: [TranscriptPart.Entry] = [], room = size
        while place > 0, room > 0 || changed[place - 1] <= seen {
            place -= 1
            guard changed[place] > seen else { continue }
            entries.append(.init(place: place, item: items[place]))
            room -= items[place].size
        }
        return TranscriptPart(entries: entries.reversed(), mark: .init(run: run, revision: revision), rest: place)
    }

    private func endingCutOffTool(_ item: TranscriptItem) -> TranscriptItem {
        guard case .tool(var use) = item.kind, use.status == .running, item.date < openedAt else { return item }
        var item = item
        use.status = .failed
        item.kind = .tool(use)
        return item
    }

    /// Adds an entry, or replaces the one with the same id.
    func put(_ item: TranscriptItem) {
        drafts[item.id] = nil
        draftsToSend.remove(item.id)
        place(item)
        disk.append([item], to: path)
        onChange?([item])
    }

    func add(_ kind: TranscriptItem.Kind, at date: Date) {
        put(TranscriptItem(date: date, kind: kind))
    }

    /// Adds to an entry of text that is still being written. `put` with the same id ends it.
    func extendDraft(_ id: String, from date: Date, with text: String) {
        drafts[id, default: Draft(id: id, date: date)].text += text
        draftsToSend.insert(id)
        guard sendTask == nil else { return }
        sendTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            self?.sendDrafts()
        }
    }

    private func sendDrafts() {
        sendTask = nil
        let changed = draftsToSend.compactMap { drafts[$0] }.filter { !$0.text.trimmed.isEmpty }.sorted { $0.date < $1.date }.map(\.item)
        draftsToSend = []
        changed.forEach(place)
        if !changed.isEmpty { onChange?(changed) }
        if ContinuousClock.now - lastDraftSave > .seconds(2) { saveDrafts() }
    }

    private func placeDrafts() {
        for draft in drafts.values.sorted(by: { $0.date < $1.date }) where !draft.text.trimmed.isEmpty { place(draft.item) }
    }

    func draftText(_ id: String) -> String? { drafts[id]?.text }

    /// Forgets a draft that came to nothing.
    func dropDraft(_ id: String) {
        drafts[id] = nil
        draftsToSend.remove(id)
    }

    /// Writes text that is still streaming, for when Redcar is about to quit.
    func saveDrafts() {
        lastDraftSave = .now
        if !drafts.isEmpty { disk.append(drafts.values.sorted { $0.date < $1.date }.map(\.item), to: path) }
    }

    /// Frees the memory. Everything is on disk.
    func unload() {
        guard loading == nil, drafts.isEmpty else { return }
        items = nil
    }

    private func place(_ item: TranscriptItem) {
        revision += 1
        if let place = places[item.id] {
            changed[place] = revision
            items?[place] = item
        } else {
            places[item.id] = changed.count
            changed.append(revision)
            items?.append(item)
        }
        if items == nil, loading != nil { changedWhileLoading.append(item) }
    }
}

private extension TranscriptItem {
    var size: Int {
        let text = switch kind {
        case .user(let text, _, _), .assistant(let text), .note(let text), .problem(let text): text.utf8.count
        case .tool(let use): use.detail.utf8.count + (use.output?.utf8.count ?? 0)
        }
        return text + 200
    }
}
#endif
