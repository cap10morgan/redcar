import Foundation
import Observation
import RedcarModel

/// The conversation as the screen shows it: folded, read and searchable.
@MainActor
@Observable
final class TranscriptModel {
    /// Nil until the conversation has arrived.
    private(set) var rows: [TranscriptRow]?
    /// Whether there is more before `rows`: on its way from another Mac, or not read yet.
    private(set) var hasEarlier = false
    /// The last change put rows before the others, so what is on screen has to be held by its distance to the end.
    private(set) var growsUpwards = false
    private(set) var expanded: Set<String> = []

    // Find
    var isFinding = false { didSet { if !isFinding { query = "" } } }
    var query = "" { didSet { if query != oldValue { search() } } }
    private(set) var matches: [TranscriptItem.ID] = []
    private(set) var currentMatch: TranscriptItem.ID?
    /// A row to bring into view. The view clears it.
    var target: String?

    @ObservationIgnored private let builder = TranscriptRowBuilder()
    @ObservationIgnored private var items: [TranscriptItem] = []
    @ObservationIgnored private var isWhole = true
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var version = 0

    func show(_ items: [TranscriptItem], isWhole: Bool = true) {
        self.items = items
        self.isWhole = isWhole
        rebuild()
        if !query.isEmpty { search(keepingPlace: true) }
    }

    func toggle(_ id: String) {
        if expanded.remove(id) == nil { expanded.insert(id) }
        rebuild()
    }

    /// One build at a time; whatever changed meanwhile goes into the next. A streaming answer changes
    /// many times a second, so builds also keep a little distance.
    private func rebuild() {
        version += 1
        guard building == nil else { return }
        building = Task {
            var built = -1
            while built != version {
                built = version
                // Show the newest messages at once, then catch up on the rest.
                let (rows, isComplete) = await builder.rows(for: items, expanded: expanded, budget: .milliseconds(rows == nil ? 40 : 250))
                growsUpwards = self.rows?.first.map { $0.id != rows.first?.id } ?? false
                self.rows = rows
                hasEarlier = !isComplete || !isWhole
                if !isComplete { built = -1 }
                if built != version { try? await Task.sleep(for: .milliseconds(80)) }
            }
            building = nil
        }
    }

    // MARK: Find

    var matchPosition: Int? { currentMatch.flatMap(matches.firstIndex).map { $0 + 1 } }

    func step(_ offset: Int) {
        guard !matches.isEmpty else { return }
        let now = currentMatch.flatMap(matches.firstIndex) ?? 0
        go(to: matches[(now + offset + matches.count) % matches.count])
    }

    private func search(keepingPlace: Bool = false) {
        searching?.cancel()
        guard !query.isEmpty else {
            matches = []
            currentMatch = nil
            return
        }
        searching = Task { [query, items] in
            if !keepingPlace { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let found = await Task.detached { TranscriptSearch.matches(for: query, in: items) }.value
            guard !Task.isCancelled else { return }
            matches = found
            if let currentMatch, found.contains(currentMatch), keepingPlace { return }
            // People usually look for something recent.
            if let last = found.last { go(to: last) } else { currentMatch = nil }
        }
    }

    private func go(to id: TranscriptItem.ID) {
        currentMatch = id
        if let group = TranscriptRowBuilder.group(containing: id, in: items) { expanded.insert(group) }
        if case .tool(let tool)? = items.first(where: { $0.id == id })?.kind, tool.output?.localizedStandardContains(query) == true { expanded.insert(id) }
        rebuild()
        Task {
            await building?.value
            target = TranscriptSearch.row(showing: query, of: id, in: rows ?? [])
        }
    }
}
