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
    private var places: [String: Int] = [:]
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
        items = loaded.map(endingCutOffTool)
        places = Dictionary(loaded.enumerated().map { ($1.id, $0) }) { first, _ in first }
        for item in changedWhileLoading { place(item) }
        placeDrafts()
        changedWhileLoading = []
        self.loading = nil
        return items ?? []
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
        places = [:]
    }

    private func place(_ item: TranscriptItem) {
        guard items != nil else {
            if loading != nil { changedWhileLoading.append(item) }
            return
        }
        if let place = places[item.id] {
            items?[place] = item
        } else {
            places[item.id] = items?.count
            items?.append(item)
        }
    }
}
#endif
