import RedcarCore
import SwiftUI

struct TriggersView: View {
    @Environment(RedcarEngine.self) private var engine
    /// What clicking a trigger does: open a Claude session to modify it. Settings stay one
    /// click away behind each row's gear. When nil, a click opens the settings.
    var modify: ((LoadedPlugin) throws -> Void)?

    /// Categories start collapsed.
    @State private var expanded: Set<String> = []
    @State private var settingsFor: LoadedPlugin?
    @State private var categorySettings: CategoryID?
    @State private var modifyError: String?

    var body: some View {
        Group {
            if engine.registry.plugins.isEmpty {
                ContentUnavailableView {
                    Label("No triggers yet", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("Drop a plugin folder into the plugins folder and it shows up here right away.")
                } actions: {
                    Button("Open plugins folder", action: openPluginsFolder)
                }
            } else {
                List {
                    ForEach(engine.registry.categories, id: \.name) { category in
                        DisclosureGroup(isExpanded: isExpanded(category.name)) {
                            ForEach(category.plugins) { plugin in
                                PluginRow(plugin: plugin, open: { open(plugin) }, settings: { settingsFor = plugin })
                            }
                        } label: {
                            HStack {
                                Label {
                                    Text(category.name).font(.headline)
                                } icon: {
                                    PluginImage(file: category.icon, symbol: "folder")
                                }
                                Spacer()
                                if engine.registry.login(category: category.name) != nil
                                    || !engine.registry.sharedFields(category: category.name).isEmpty {
                                    Button("\(category.name) settings", systemImage: "gearshape") {
                                        categorySettings = CategoryID(name: category.name)
                                    }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .help("Sign in and other settings shared by every \(category.name) trigger")
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Triggers")
        .toolbar {
            Button("Open plugins folder", systemImage: "folder", action: openPluginsFolder)
        }
        .sheet(item: $settingsFor) { plugin in
            SheetFrame(title: plugin.displayName) { PluginDetail(plugin: plugin) }
        }
        .sheet(item: $categorySettings) { category in
            SheetFrame(title: "\(category.name) settings") { CategorySettings(category: category.name) }
        }
        .alert("Couldn't start Claude", isPresented: Binding(get: { modifyError != nil }, set: { if !$0 { modifyError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(modifyError ?? "")
        }
    }

    private func open(_ plugin: LoadedPlugin) {
        guard let modify else { settingsFor = plugin; return }
        do { try modify(plugin) } catch { modifyError = error.localizedDescription }
    }

    private func isExpanded(_ name: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(name) },
            set: { if $0 { expanded.insert(name) } else { expanded.remove(name) } }
        )
    }

    private func openPluginsFolder() {
        try? FileManager.default.createDirectory(at: engine.paths.plugins, withIntermediateDirectories: true)
        NSWorkspace.shared.open(engine.paths.plugins)
    }
}

private struct CategoryID: Identifiable {
    let name: String
    var id: String { name }
}

private struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
        }
        .frame(minWidth: 480, minHeight: 420)
        .navigationTitle(title)
    }
}

private struct PluginRow: View {
    let plugin: LoadedPlugin
    let open: () -> Void
    let settings: () -> Void

    var body: some View {
        HStack {
            Button(action: open) { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Modify this trigger with Claude")
            Spacer()
            Button("Settings", systemImage: "gearshape", action: settings)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Settings, status and log")
        }
        .contextMenu {
            Button("Modify with Claude…", action: open)
            Button("Settings…", action: settings)
        }
    }

    private var label: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.displayName)
                Text(statusText(plugin))
                    .font(.caption)
                    .foregroundStyle(plugin.problem == nil ? Color.secondary : Color.red)
                    .lineLimit(1)
            }
        } icon: {
            PluginImage(file: plugin.iconFile, symbol: plugin.manifest?.icon ?? "puzzlepiece.extension")
        }
    }
}

func statusText(_ plugin: LoadedPlugin) -> String {
    if let problem = plugin.problem { return problem }
    if !plugin.enabled { return "Off" }
    if !plugin.missingConfig.isEmpty { return "Needs settings" }
    switch plugin.triggerStatus {
    case .idle: return "Starting"
    case .running: return "Checking now"
    case .waiting(let next): return "Next check \(next.formatted(date: .omitted, time: .shortened))"
    case .restarting(let at, let code): return "Exited (\(code)), restarting \(at.formatted(date: .omitted, time: .standard))"
    case .failed(let why): return why
    case .stopped: return "Stopped"
    }
}

private struct PluginDetail: View {
    @Environment(RedcarEngine.self) private var engine
    let plugin: LoadedPlugin

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: statusText(plugin))
                if let m = plugin.manifest {
                    if let d = m.description { Text(d).foregroundStyle(.secondary) }
                    LabeledContent("Version", value: m.version)
                    LabeledContent("Trigger", value: m.trigger.mode == .poll ? "Every \(m.trigger.intervalSeconds)s" : "Streaming")
                    LabeledContent("Runs Claude", value: m.action.autoRun ? "Automatically" : "After you approve")
                }
                Toggle("Enabled", isOn: Binding(
                    get: { plugin.enabled },
                    set: { engine.registry.setEnabled($0, for: plugin) }
                ))
                HStack {
                    Button("Check now") { engine.registry.pollNow(plugin) }
                        .disabled(plugin.manifest?.trigger.mode != .poll || !plugin.isRunning)
                    Button("Forget seen events") { engine.registry.resetSeen(plugin) }
                        .help("The next check treats everything as new")
                        .disabled(!plugin.isRunning)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([plugin.directory]) }
                }
            }

            if let m = plugin.manifest, m.config.contains(where: { !$0.shared }) {
                ConfigSection(
                    fields: m.config.filter { !$0.shared },
                    stored: engine.configStore.storedValues(owner: m.id),
                    save: { values in
                        try engine.configStore.save(values, for: m)
                        engine.registry.configChanged(plugin)
                    }
                )
            }
            if !plugin.missingConfig.filter(\.shared).isEmpty {
                Text("Open \(plugin.category) settings (the gear beside \(plugin.category)) to finish setting this up.")
                    .foregroundStyle(.orange)
            }

            Section("Log") {
                ScrollView {
                    Text(plugin.log.suffix(200).joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 80, maxHeight: 200)
            }
        }
        .formStyle(.grouped)
    }
}

/// Sign-in and other settings shared by every trigger in a category. When the plugins
/// declare a login, signing in is one button; typed settings move under "More settings".
private struct CategorySettings: View {
    @Environment(RedcarEngine.self) private var engine
    let category: String
    @State private var status: ServiceLogin.Status?
    @State private var signingIn = false
    @State private var output: [String] = []
    @State private var showMore = false

    var body: some View {
        let fields = engine.registry.sharedFields(category: category)
        let login = engine.registry.login(category: category)
        Form {
            if let login {
                Section("Account") {
                    HStack {
                        statusLabel
                        Spacer()
                        if signingIn {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(isSignedIn ? "Log in again" : "Log in") { Task { await signIn(login) } }
                                .keyboardShortcut(isSignedIn ? nil : .defaultAction)
                        }
                    }
                    if !output.isEmpty {
                        Text(output.suffix(8).joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if !fields.isEmpty {
                    DisclosureGroup("More settings", isExpanded: $showMore) { configSection(fields) }
                }
            } else {
                configSection(fields)
            }
        }
        .formStyle(.grouped)
        .task {
            if let login { status = await ServiceLogin.check(login) }
        }
    }

    private func configSection(_ fields: [PluginManifest.ConfigField]) -> some View {
        ConfigSection(
            fields: fields,
            stored: engine.configStore.storedValues(owner: ConfigStore.categoryOwner(category)),
            save: { try engine.registry.saveShared($0, category: category) }
        )
    }

    private var isSignedIn: Bool {
        if case .signedIn = status { return true }
        return false
    }

    @ViewBuilder private var statusLabel: some View {
        switch status {
        case .signedIn(let who): Label(who, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .signedOut(let why): Label(why, systemImage: "person.crop.circle.badge.xmark").foregroundStyle(.secondary)
        case .unknown: Text("Sign in to use \(category) triggers")
        case nil: Text("Checking…").foregroundStyle(.secondary)
        }
    }

    private func signIn(_ login: ServiceLogin.Context) async {
        signingIn = true
        output = []
        let ok = await ServiceLogin.login(login) { line in
            Task { @MainActor in output.append(line) }
        }
        status = await ServiceLogin.check(login)
        if ok {
            if case .unknown = status { status = .signedIn("Signed in") }
            engine.registry.restart(category: category)
        }
        signingIn = false
    }
}

/// Edits config fields. Secrets are never shown; an empty secret box keeps what's stored.
private struct ConfigSection: View {
    let fields: [PluginManifest.ConfigField]
    let stored: [String: String]
    let save: ([String: String]) throws -> Void
    @State private var values: [String: String] = [:]
    @State private var status: String?

    var body: some View {
        Section("Settings") {
            ForEach(fields) { field in
                ConfigFieldEditor(field: field, value: Binding(get: { values[field.key] ?? "" }, set: { values[field.key] = $0 }))
            }
            HStack {
                if let status { Text(status).foregroundStyle(.secondary) }
                Spacer()
                Button("Save", action: commit).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear {
            var v = stored
            for field in fields where v[field.key] == nil && field.type != .secret {
                if let d = field.defaultValue { v[field.key] = d }
            }
            values = v
        }
    }

    private func commit() {
        var toSave = values
        for field in fields where field.type == .secret && (toSave[field.key] ?? "").isEmpty {
            toSave[field.key] = nil
        }
        do {
            try save(toSave)
            status = "Saved"
        } catch {
            status = error.localizedDescription
        }
    }
}

private struct ConfigFieldEditor: View {
    let field: PluginManifest.ConfigField
    @Binding var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch field.type {
            case .secret:
                SecureField(label, text: $value, prompt: Text("Stored in Keychain"))
            case .bool:
                Toggle(label, isOn: Binding(get: { value == "true" }, set: { value = $0 ? "true" : "false" }))
            case .path:
                HStack {
                    TextField(label, text: $value)
                    Button("Choose…", action: choose)
                }
            case .string, .number:
                TextField(label, text: $value)
            }
            if let help = field.help {
                Text(help).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var label: String { field.required ? "\(field.label) *" : field.label }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { value = url.path }
    }
}

/// An image file from a plugin folder, else an SF Symbol. Like AppKit's named images, a file
/// whose name ends in "Template" (githubTemplate.png) is tinted to match light or dark mode;
/// other images keep their own colors.
private struct PluginImage: View {
    let file: URL?
    let symbol: String

    var body: some View {
        if let file, let image = NSImage(contentsOf: file) {
            let _ = image.isTemplate = file.deletingPathExtension().lastPathComponent.hasSuffix("Template")
            Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
        } else {
            Image(systemName: symbol)
        }
    }
}
