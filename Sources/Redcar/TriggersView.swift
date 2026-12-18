import RedcarCore
import SwiftUI

struct TriggersView: View {
    @Environment(RedcarEngine.self) private var engine
    /// Opens a Claude session to modify a trigger (the dialog's Modify button).
    var modify: ((LoadedPlugin) throws -> Void)?

    /// Categories start collapsed.
    @State private var expanded: Set<String> = []
    @State private var dialogFor: LoadedPlugin?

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
                                Button { dialogFor = plugin } label: {
                                    PluginRow(plugin: plugin)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        } label: {
                            Label {
                                Text(category.name).font(.headline)
                            } icon: {
                                PluginImage(file: category.icon, symbol: "folder")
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
        .sheet(item: $dialogFor) { plugin in
            TriggerDialog(plugin: plugin, modify: modify)
        }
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

private struct PluginRow: View {
    let plugin: LoadedPlugin

    var body: some View {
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

/// Everything about one trigger: the service account, all its settings, status and log,
/// and a Modify button that opens a Claude session to change it.
private struct TriggerDialog: View {
    @Environment(RedcarEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    let plugin: LoadedPlugin
    let modify: ((LoadedPlugin) throws -> Void)?
    @State private var modifyError: String?
    /// Bumped when a login fills in settings, so the settings form reloads.
    @State private var configVersion = 0

    var body: some View {
        VStack(spacing: 0) {
            header.padding()
            Divider()
            Form {
                if let login = engine.registry.login(category: plugin.category) {
                    AccountSection(category: plugin.category, login: login) { configVersion += 1 }
                }
                if let m = plugin.manifest, !m.config.isEmpty {
                    ConfigSection(
                        fields: m.config,
                        stored: storedValues(m),
                        save: { values in
                            try engine.registry.saveShared(values, category: plugin.category)
                            try engine.configStore.save(values, for: m)
                            engine.registry.configChanged(plugin)
                        }
                    )
                    .id(configVersion)
                }
                statusSection
                Section("Log") {
                    ScrollView {
                        Text(plugin.log.suffix(200).joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 60, maxHeight: 160)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if modify != nil {
                    Button("Modify…", systemImage: "sparkles", action: startModify)
                        .help("Open a Claude session to change what this trigger does")
                }
                if let modifyError { Text(modifyError).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 640)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            PluginImage(file: plugin.iconFile ?? plugin.categoryIconFile, symbol: plugin.manifest?.icon ?? "puzzlepiece.extension")
                .font(.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(plugin.displayName).font(.title2.bold())
                if let d = plugin.manifest?.description { Text(d).foregroundStyle(.secondary) }
                Text(statusText(plugin)).font(.caption)
                    .foregroundStyle(plugin.problem == nil ? Color.secondary : Color.red)
            }
            Spacer()
        }
    }

    private var statusSection: some View {
        Section("Status") {
            Toggle("Enabled", isOn: Binding(
                get: { plugin.enabled },
                set: { engine.registry.setEnabled($0, for: plugin) }
            ))
            if let m = plugin.manifest {
                LabeledContent("Checks", value: m.trigger.mode == .poll ? "Every \(m.trigger.intervalSeconds)s" : "Continuously")
                LabeledContent("Starts Claude", value: m.action.autoRun ? "Automatically" : "After you approve")
                LabeledContent("Version", value: m.version)
            }
            HStack {
                Button("Check now") { engine.registry.pollNow(plugin) }
                    .disabled(plugin.manifest?.trigger.mode != .poll || !plugin.isRunning)
                Button("Forget seen events") { engine.registry.resetSeen(plugin) }
                    .help("The next check treats everything as new")
                    .disabled(!plugin.isRunning)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([plugin.directory]) }
            }
        }
    }

    /// Shared fields come from the category's store, the rest from the plugin's.
    private func storedValues(_ m: PluginManifest) -> [String: String] {
        let own = engine.configStore.storedValues(owner: m.id)
        let shared = engine.configStore.storedValues(owner: ConfigStore.categoryOwner(plugin.category))
        var out: [String: String] = [:]
        for field in m.config {
            if let v = (field.shared ? shared : own)[field.key] { out[field.key] = v }
        }
        return out
    }

    private func startModify() {
        do {
            try modify?(plugin)
            dismiss()
        } catch {
            modifyError = error.localizedDescription
        }
    }
}

/// The service account: a Log in button until signed in, then who you're signed in as.
private struct AccountSection: View {
    @Environment(RedcarEngine.self) private var engine
    let category: String
    let login: ServiceLogin.Context
    /// Called when signing in filled in settings.
    let onDiscovered: () -> Void
    @State private var status: ServiceLogin.Status?
    @State private var signingIn = false
    @State private var output: [String] = []

    var body: some View {
        Section("\(category) account") {
            HStack {
                switch status {
                case .signedIn(let who):
                    Label(who, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                case nil:
                    Text("Checking…").foregroundStyle(.secondary)
                    Spacer()
                default:
                    Text("Not signed in to \(category)").foregroundStyle(.secondary)
                    Spacer()
                    if signingIn {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Log in to \(category)") { Task { await signIn() } }
                    }
                }
            }
            // The login's own words ("Your code is ABCD-1234 (already copied)") are the
            // instructions, so the newest line is shown large.
            if signingIn || !isSignedIn, let last = output.last {
                ForEach(Array(output.suffix(4).dropLast().enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text(last).font(.title3.weight(.medium)).textSelection(.enabled)
            }
        }
        .task { await refresh() }
    }

    private var isSignedIn: Bool {
        if case .signedIn = status { return true }
        return false
    }

    /// Runs check, filling any empty settings it reports (e.g. from an earlier login).
    private func refresh() async {
        // Re-read the context each time: saved settings change what check sees.
        let (checked, found) = await ServiceLogin.checkAndDiscover(engine.registry.login(category: category) ?? login)
        status = checked
        if (try? engine.registry.applyDiscovered(found, category: category, onlyEmpty: true)) == true {
            onDiscovered()
        }
    }

    private func signIn() async {
        signingIn = true
        output = []
        let (ok, discovered) = await ServiceLogin.login(login) { line in
            Task { @MainActor in output.append(line) }
        }
        if ok, !discovered.isEmpty {
            _ = try? engine.registry.applyDiscovered(discovered, category: category)
            onDiscovered()
        }
        await refresh()
        if ok {
            if case .unknown = status { status = .signedIn("Signed in to \(category)") }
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
