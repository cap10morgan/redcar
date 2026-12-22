import Foundation
import Observation
import RedcarModel

@MainActor
@Observable
final class ChangesModel {
    var scope: Changes.Scope = .branch
    private(set) var files: [FileDiff]?
    private(set) var base = ""
    /// Why there is nothing to show.
    private(set) var note: String?
    private(set) var problem: String?
    private(set) var isLoading = false
    /// Files the person has folded away, or has opened although they are large.
    var folded: Set<String> = []
    var opened: Set<String> = []

    /// More lines than this stay folded until asked for.
    static let largeFile = 2_000

    func isFolded(_ file: FileDiff) -> Bool {
        if folded.contains(file.id) { return true }
        return (file.lines?.count ?? 0) > Self.largeFile && !opened.contains(file.id)
    }

    func toggle(_ file: FileDiff) {
        if isFolded(file) {
            folded.remove(file.id)
            opened.insert(file.id)
        } else {
            folded.insert(file.id)
        }
    }

    /// Keeps showing what it has until the new diff is ready.
    func load(_ agent: Agent.ID, from host: HostModel) async {
        let scope = scope
        isLoading = true
        defer { if scope == self.scope { isLoading = false } }
        do {
            guard case .changes(let changes) = try await host.perform(.loadChanges(agent, scope)) else { return }
            let files = await Task.detached { changes.files.map(FileDiff.init) }.value
            guard !Task.isCancelled, scope == self.scope else { return }
            self.files = files
            base = changes.base
            note = changes.note
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    func changeScope(to scope: Changes.Scope) {
        guard scope != self.scope else { return }
        self.scope = scope
        files = nil
        note = nil
        problem = nil
    }
}
