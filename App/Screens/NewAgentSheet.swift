import PhotosUI
import RedcarModel
import SwiftUI
import UniformTypeIdentifiers

/// Starts an agent by hand: what to do first, then where and how.
struct NewAgentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.dismiss) private var dismiss
    @AppStorage(NewAgentChoices.key, store: .redcar) private var remembered = Data()

    @State private var choices = NewAgentChoices()
    @State private var hostID: UUID?
    @State private var photos: [PhotosPickerItem] = []
    @State private var isChoosingFiles = false
    @State private var isChoosingPhotos = false
    @State private var isChoosingProject = false
    @State private var isDropping = false
    @State private var isStarting = false
    @State private var starting: Task<Void, Never>?
    @State private var problem: String?
    @State private var isWriting = false
    @State private var completion = CompletionModel()

    private var host: HostModel? { hostID.flatMap(model.host) ?? model.hosts.first }
    private var project: Project? { host?.state.projects.first { $0.path == choices.projectPath } }
    private var prompt: String { shell.newAgentPrompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canStart: Bool { !prompt.isEmpty && project != nil && host?.connection == .connected && !isStarting }

    var body: some View {
        #if os(macOS)
        form.frame(width: 560, height: shell.newAgentImages.isEmpty ? 520 : 610)
        #else
        NavigationStack { form.navigationBarTitleDisplayMode(.inline) }
        #endif
    }

    private var form: some View {
        Form {
            if !shell.unconfirmedStarts.isEmpty {
                Section {
                    ForEach(shell.unconfirmedStarts) { start in
                        UnconfirmedNote(unconfirmed: start, advice: "Look in Agents before you start it again.") { shell.putBack(start) } discard: { shell.discard(start.id) }
                    }
                }
            }
            promptSection
            Section {
                if model.hosts.count > 1 { hostPicker }
                projectPicker
                if let project { worktreeToggle(project) }
            } footer: {
                if let host, host.connection != .connected {
                    Label("\(host.state.host.name) can’t be reached right now.", systemImage: "wifi.exclamationmark")
                }
            }
            Section {
                ModelField(model: $choices.model)
                EffortField(effort: $choices.effort)
                PermissionModeField(mode: $choices.permissionMode)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("New Agent")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Start") { start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .tint(.carRedFill)
                    .disabled(!canStart)
                    .help("Start (⌘↩)")
            }
        }
        .safeAreaInset(edge: .bottom) { if let problem { problemRow(problem) } }
        .onAppear(perform: restore)
        .onDisappear { starting?.cancel() }
        .onChange(of: [host?.id.uuidString ?? ""] + (host?.state.projects.map(\.path) ?? [])) { old, new in
            // On the same Mac, a folder that was just added is the one they want.
            if old.first == new.first, let added = new.first(where: { !old.contains($0) }) { choices.projectPath = added } else { chooseProject() }
        }
        // Another Mac has its own settings, and this one's may still be on their way.
        .onChange(of: host?.state.settings) { old, new in if let new { choices.follow(new, insteadOf: old) } }
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { add(files: files) }
        }
        .photosPicker(isPresented: $isChoosingPhotos, selection: $photos, matching: .images)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            Task {
                for item in picked { if let data = try? await item.loadTransferable(type: Data.self) { await add([data]) } }
            }
        }
    }

    // MARK: Prompt

    private var promptSection: some View {
        Section {
            promptField
            if !shell.newAgentImages.isEmpty { imageStrip }
            Menu("Add Images", systemImage: "photo.badge.plus") {
                Button("Photo Library…", systemImage: "photo.on.rectangle") { isChoosingPhotos = true }
                Button("Choose Files…", systemImage: "folder") { isChoosingFiles = true }
                Button("Paste", systemImage: "document.on.clipboard") {
                    if !paste() { problem = "There’s no image on the clipboard." }
                }
            }
            #if os(macOS)
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            #endif
        } header: {
            #if os(macOS)
            Text("New Agent")
            #endif
        }
        .dropDestination(for: Data.self) { items, _ in
            Task { await add(items) }
            return true
        } isTargeted: { isDropping = $0 }
        .listRowBackground(isDropping ? Color.accentColor.opacity(0.12) : nil)
    }

    private var promptField: some View {
        VStack(alignment: .leading, spacing: 8) {
            ComposerTextView(
                text: Bindable(shell).newAgentPrompt,
                cursor: $completion.cursor,
                isFocused: $isWriting,
                label: "What should it do?",
                isCompleting: !completion.suggestions.isEmpty,
                returnSends: false,
                onKey: handle,
                onPasteImages: { images in Task { await add(images) } }
            )
            .labelled()
            if !completion.suggestions.isEmpty {
                SuggestionList(model: completion) { completion.accept($0, in: &shell.newAgentPrompt) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .contentShape(.rect)
        .onTapGesture { isWriting = true }
        .task(id: CompletionModel.Question(text: shell.newAgentPrompt, cursor: completion.cursor, folder: choices.projectPath, host: host?.id)) {
            guard let host, project != nil else { return completion.close() }
            await completion.update(shell.newAgentPrompt, in: choices.projectPath, on: host)
        }
    }

    private func handle(_ key: ComposerKey) -> Bool {
        if completion.handle(key, in: &shell.newAgentPrompt) { return true }
        switch key {
        case .send: start()
        case .escape: dismiss()
        case .complete, .up, .down: return false
        }
        return true
    }

    private var imageStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(Array(shell.newAgentImages.enumerated()), id: \.element.id) { index, image in
                    Image(data: image.data)?
                        .resizable()
                        .scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(.rect(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            Button("Remove image \(index + 1)", systemImage: "xmark.circle.fill") { shell.newAgentImages.removeAll { $0.id == image.id } }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .padding(4)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Image \(index + 1)")
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Where

    private var hostPicker: some View {
        Picker("Mac", selection: Binding { host?.id } set: { hostID = $0 }) {
            ForEach(model.hosts) { Text($0.state.host.name).tag(UUID?.some($0.id)) }
        }
    }

    @ViewBuilder private var projectPicker: some View {
        let projects = (host?.state.projects ?? []).sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        LabeledContent {
            HStack {
                if !projects.isEmpty {
                    Picker("Project", selection: $choices.projectPath) {
                        if project == nil { Text("Choose…").tag("") }
                        ForEach(projects) { Text($0.name).tag($0.path) }
                    }
                    .labelsHidden()
                }
                #if os(macOS)
                if host?.isLocal == true {
                    Button(projects.isEmpty ? "Choose Folder…" : "Other…") { isChoosingProject = true }
                        .fileImporter(isPresented: $isChoosingProject, allowedContentTypes: [.folder]) { result in
                            if case .success(let folder) = result { addProject(folder) }
                        }
                        .fileDialogConfirmationLabel("Choose")
                }
                #endif
            }
        } label: {
            Text("Project")
            if projects.isEmpty, host?.isLocal != true, let host {
                Text("Add one on \(host.state.host.name) first.")
            }
        }
    }

    private func worktreeToggle(_ project: Project) -> some View {
        Toggle(isOn: Binding { choices.usesWorktree && project.isGitRepository } set: { choices.usesWorktree = $0 }) {
            Text("Own worktree")
            Text(project.isGitRepository ? "Works on its own branch in a separate folder, so agents don’t get in each other’s way." : "\(project.name) isn’t a git repository.")
        }
        .disabled(!project.isGitRepository)
    }

    private func problemRow(_ problem: String) -> some View {
        Label(problem, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
    }

    // MARK: Doing it

    private func restore() {
        isWriting = true
        choices = (try? JSONDecoder().decode(NewAgentChoices.self, from: remembered)) ?? NewAgentChoices()
        hostID = choices.host.flatMap(model.host)?.id ?? model.hosts.first?.id
        if let host { choices.take(host.state.settings) }
        chooseProject()
    }

    /// Keeps the chosen project if this Mac has it, otherwise takes the one used last.
    private func chooseProject() {
        guard project == nil else { return }
        choices.projectPath = host?.state.projects.max { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }?.path ?? ""
    }

    private func start() {
        guard canStart, let host, let project else { return }
        isStarting = true
        problem = nil
        choices.host = host.id
        if let data = try? JSONEncoder().encode(choices) { remembered = data }
        let plan = AgentPlan(prompt: prompt, projectPath: project.path, model: choices.model, effort: choices.effort, permissionMode: choices.permissionMode, usesWorktree: choices.usesWorktree && project.isGitRepository)
        starting = Task {
            defer { isStarting = false }
            do {
                // A task of its own goes on when the sheet is closed.
                let id = try await Task { try await shell.startAgent(plan, on: host) }.value
                // Someone who closed this meanwhile is busy with something else.
                if Task.isCancelled {
                    if id == nil { host.reportDoubt("The connection was lost while an agent was being started. What you wrote is kept in New Agent.") }
                } else if let id, prompt.isEmpty {
                    dismiss()
                    model.open(id, on: host.id)
                }
            } catch {
                if Task.isCancelled {
                    host.problem = "The agent wasn’t started. What you wrote is back in New Agent. \(error.localizedDescription)"
                } else {
                    problem = error.localizedDescription
                }
            }
        }
    }

    #if os(macOS)
    private func addProject(_ folder: URL) {
        guard let host else { return }
        let path = folder.path(percentEncoded: false)
        if let known = host.state.projects.first(where: { $0.path == path || $0.path + "/" == path }) {
            choices.projectPath = known.path
            return
        }
        Task {
            do { _ = try await host.perform(.addProject(path: path)) } catch { problem = error.localizedDescription }
        }
    }
    #endif

    // MARK: Images

    private func paste() -> Bool {
        let found = ComposerImage.onClipboard()
        guard !found.isEmpty else { return false }
        Task { await add(found) }
        return true
    }

    private func add(files: [URL]) {
        Task {
            for file in files {
                let isScoped = file.startAccessingSecurityScopedResource()
                defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: file) { await add([data]) }
            }
        }
    }

    private func add(_ items: [Data]) async {
        problem = nil
        for data in items {
            if let image = await ComposerImage.prepare(data) { shell.newAgentImages.append(.init(data: image)) } else { problem = ComposerImage.unreadable }
        }
    }
}

/// Where and how the next agent starts. Only where is remembered: how comes from the Mac's settings each time.
struct NewAgentChoices: Codable, Equatable {
    static let key = "newAgentChoices"

    var host: UUID?
    var projectPath = ""
    var model: String?
    var effort: Effort?
    var permissionMode = PermissionMode.acceptEdits
    var usesWorktree = true

    private enum CodingKeys: CodingKey { case host, projectPath }

    mutating func take(_ settings: HostSettings) {
        model = settings.defaultModel
        effort = settings.defaultEffort
        permissionMode = settings.defaultPermissionMode
        usesWorktree = settings.defaultUsesWorktree
    }

    /// Takes the new settings unless something was chosen that differs from the old ones.
    mutating func follow(_ new: HostSettings, insteadOf old: HostSettings?) {
        var untouched = self
        if let old { untouched.take(old) }
        if untouched == self { take(new) }
    }
}
