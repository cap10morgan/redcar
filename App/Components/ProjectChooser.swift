import RedcarModel
import SwiftUI

/// What there is to choose from, for what was typed.
struct ProjectChoices {
    struct Choice: Equatable, Identifiable {
        var place: Place
        var detail: String
        var id: Place { place }
    }

    /// Typed in full, and not in the lists.
    var typed: Choice?
    /// The one used last comes first, and other folders the host has after them.
    var projects: [Choice]
    var repositories: [Choice]
    /// What Return takes. Something typed may be only the beginning of a name, so what is listed comes before it.
    var best: Place?
    var all: [Choice] { [typed].compactMap(\.self) + projects + repositories }

    init(_ query: String, projects: [Project], folders: [String] = [], repositories: [Repository], except: Place? = nil) {
        let words = query.split(whereSeparator: \.isWhitespace)
        func fits(_ choice: Choice) -> Bool { choice.place != except && words.allSatisfy { "\(choice.place.text) \(choice.detail)".localizedStandardContains($0) } }
        let paths = projects.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }.map(\.path)
        self.projects = (paths + folders.filter { !paths.contains($0) })
            .map { Choice(place: .folder($0), detail: ($0 as NSString).abbreviatingWithTildeInPath) }.filter(fits)
        self.repositories = repositories.map { Choice(place: .repository($0.name), detail: $0.about) }.filter(fits)
        let listed = all.map(\.place), place = Self.place(in: query), same = listed.first { $0.text.lowercased() == place?.text.lowercased() }
        if let place, same == nil { typed = Choice(place: place, detail: "") }
        best = same ?? listed.first ?? place
    }

    /// The one below or above, stopping at the ends. Nil if there is none at all.
    func step(_ step: Int, from place: Place?) -> Place? {
        let all = all.map(\.place)
        guard let first = all.first, let last = all.last else { return nil }
        guard let index = place.flatMap(all.firstIndex) else { return step > 0 ? first : last }
        return all[min(max(index + step, 0), all.count - 1)]
    }

    /// `owner/name`, also out of a GitHub address, or a folder's full path.
    static func place(in text: String) -> Place? {
        let text = text.withoutPadding
        if let match = text.wholeMatch(of: /(?:(?:https?|ssh):\/\/)?(?:git@)?(?:www\.)?github\.com[\/:]([^\/\s]+\/[^\/\s?#]+?)(?:\.git)?(?:[\/?#].*)?/.ignoresCase()) {
            return Place.isRepository(String(match.1)) ? .repository(String(match.1)) : nil
        }
        return Place(text)
    }
}

/// Asks where an agent should work: in a project or another clone on the host, a repository on GitHub, or a folder.
struct ProjectChooser: View {
    let host: HostModel
    var title = "Choose a Project"
    var confirm = "Choose"
    /// Where it is already.
    var except: Place?
    /// What choosing it leads to, said before it is chosen.
    var consequence: ((Place?) -> String)?
    /// The sheet closes when this is done. It shows what goes wrong itself. The second parameter is called if the
    /// connection goes, while nobody knows whether it was done.
    let choose: @MainActor (Place, @MainActor () -> Void) async throws -> Void

    private enum Loading: Equatable { case running, done, failed(String) }

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var picked: Place?
    @State private var folders: [String] = []
    @State private var repositories: [Repository] = []
    @State private var loading = Loading.running
    @State private var loads = 0
    @State private var isAddingFolder = false
    @State private var working: Task<Void, Never>?
    @State private var isUnsure = false
    @State private var problem: String?
    @FocusState private var isTyping: Bool

    private var choices: ProjectChoices {
        ProjectChoices(query, projects: host.state.projects, folders: folders, repositories: repositories, except: except)
    }

    var body: some View {
        let choices = choices, selected = selected(in: choices)
        NavigationStack {
            ScrollViewReader { proxy in
                list(choices, selected: selected).onChange(of: picked) { _, place in if let place { proxy.scrollTo(place) } }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { status(selected) }
            #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                TextField("Search, or type owner/name", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused($isTyping)
                    .onSubmit(takeSelected)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
            #else
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search, or type owner/name")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(of: .search, takeSelected)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .disabled(working != nil)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isUnsure ? "Close" : "Cancel") {
                        // On a Mac a sheet doesn't always hear that it is gone.
                        working?.cancel()
                        dismiss()
                    }
                    .disabled(working != nil && !isUnsure)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirm, action: takeSelected).tint(.carRedFill).disabled(selected == nil || working != nil)
                }
            }
        }
        #if os(macOS)
        .frame(width: 500, height: 540)
        #endif
        .interactiveDismissDisabled(working != nil && !isUnsure)
        .addsProject(to: host, isPresented: $isAddingFolder) { path in
            query = ""
            picked = .folder(path)
        }
        .task(id: loads) { await load() }
        .onAppear { isTyping = true }
        // Something went wrong, and the field was turned off meanwhile.
        .onChange(of: working == nil) { if working == nil { isTyping = true } }
        .onDisappear { working?.cancel() }
        .onChange(of: query) { picked = nil }
    }

    private func list(_ choices: ProjectChoices, selected: Place?) -> some View {
        List {
            if let typed = choices.typed { Section { row(typed, isSelected: typed.place == selected) } }
            Section("On \(host.here)") {
                ForEach(choices.projects) { row($0, isSelected: $0.place == selected) }
                if query.isEmpty {
                    Button { isAddingFolder = true } label: { ChoiceLabel(title: "Add a Folder…", symbol: "folder.badge.plus") }.buttonStyle(.plain)
                } else if choices.projects.isEmpty, loading == .done {
                    Text("No project fits.").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(choices.repositories) { row($0, isSelected: $0.place == selected) }
                switch loading {
                case .running:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Asking GitHub for your repositories…").foregroundStyle(.secondary)
                    }
                case .failed(let reason):
                    LabeledContent { Button("Try Again") { loads += 1 } } label: { ProblemLabel(reason) }
                case .done where choices.repositories.isEmpty:
                    Text(repositories.isEmpty ? "No other repositories of yours were found." : "No repository of yours fits.").foregroundStyle(.secondary)
                case .done: EmptyView()
                }
            } header: {
                Text("On GitHub")
            } footer: {
                Text("Cloned when an agent starts there, if it isn’t on \(host.here). For any other repository, type owner/name or paste its address.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ choice: ProjectChoices.Choice, isSelected: Bool) -> some View {
        Button { picked = choice.place } label: {
            ChoiceLabel(title: choice.place.name, detail: choice.detail, symbol: choice.place.symbol, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .id(choice.place)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.12) : nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Says what will happen, how it is going, or what went wrong.
    @ViewBuilder private func status(_ selected: Place?) -> some View {
        if consequence != nil || working != nil || problem != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let consequence { Text(consequence(selected)).foregroundStyle(.secondary) }
                if working != nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(isUnsure ? "\(Unconfirmed.title). Redcar asks \(host.state.host.name) as soon as it is back." : "One moment…")
                    }
                } else if let problem {
                    ProblemLabel(problem)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
            // As with other bars: the list needs the room.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    /// While someone types, the first that fits, until they say otherwise.
    private func selected(in choices: ProjectChoices) -> Place? {
        if let picked, choices.all.contains(where: { $0.place == picked }) { return picked }
        return query.withoutPadding.isEmpty ? nil : choices.best
    }

    /// Looks anew at what there is to choose from. The field keeps what it was given when it was last typed in, and
    /// repositories may have arrived since.
    private func takeSelected() { take(selected(in: choices)) }

    /// Looks anew too, for the same reason.
    private func move(_ step: Int) -> KeyPress.Result {
        let choices = choices
        guard let next = choices.step(step, from: selected(in: choices)) else { return .ignored }
        picked = next
        return .handled
    }

    private func load() async {
        loading = .running
        do {
            async let onGitHub = host.perform(.loadRepositories)
            if case .folders(let found) = try await host.perform(.loadFolders) { folders = found }
            if case .repositories(let found) = try await onGitHub { repositories = found }
            loading = .done
        } catch {
            if !Task.isCancelled { loading = .failed(error.localizedDescription) }
        }
    }

    private func take(_ place: Place?) {
        guard let place, working == nil else { return }
        problem = nil
        working = Task {
            do {
                // In a task of its own, which goes on when this is closed.
                try await Task {
                    var place = place
                    if case .folder(let path) = place, !host.state.projects.contains(where: { $0.path == path }) { place = .folder(try await host.addProject(path)) }
                    try await choose(place) { isUnsure = true }
                }.value
                if !Task.isCancelled { dismiss() }
            } catch {
                let isLost = error is UnconfirmedError
                let words = isLost ? "The connection was lost, and nobody can tell whether “\(confirm)” worked. Look in Agents before you try again." : error.localizedDescription
                // Someone who has closed this would never hear of it.
                if !Task.isCancelled { problem = words } else if isLost { host.reportDoubt(words) } else { host.problem = "“\(confirm)” didn’t work. \(words)" }
            }
            isUnsure = false
            working = nil
        }
    }
}

private struct ChoiceLabel: View {
    let title: String
    var detail = ""
    let symbol: String
    var isSelected = false

    var body: some View {
        IconRow {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isSelected { Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold).accessibilityHidden(true) }
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
    }
}

extension Place {
    var symbol: String {
        switch self {
        case .folder: "folder"
        case .repository: "arrow.down.circle"
        }
    }
}
