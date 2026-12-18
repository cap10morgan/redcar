import RedcarCore
import SwiftUI

struct TriggersView: View {
    @Environment(RedcarEngine.self) private var engine
    @State private var selectedID: String?
    /// Categories start collapsed.
    @State private var expanded: Set<String> = []

    var body: some View {
        let plugins = engine.registry.plugins
        Group {
            if plugins.isEmpty {
                ContentUnavailableView {
                    Label("No triggers yet", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("Drop a plugin folder into the plugins folder and it shows up here right away.")
                } actions: {
                    Button("Open plugins folder", action: openPluginsFolder)
                }
            } else {
                HSplitView {
                    List(selection: $selectedID) {
                        ForEach(engine.registry.categories, id: \.name) { category in
                            DisclosureGroup(isExpanded: isExpanded(category.name)) {
                                ForEach(category.plugins) { plugin in
                                    PluginRow(plugin: plugin).tag(plugin.id)
                                }
                            } label: {
                                Label {
                                    Text(category.name).font(.headline)
                                } icon: {
                                    PluginImage(file: category.icon, symbol: "folder")
                                }
                                .badge(category.plugins.count)
                            }
                        }
                    }
                    .frame(minWidth: 220, idealWidth: 260)
                    Group {
                        if let plugin = plugins.first(where: { $0.id == selectedID }) {
                            PluginDetail(plugin: plugin).id(plugin.id)
                        } else {
                            ContentUnavailableView("Select a trigger", systemImage: "puzzlepiece.extension")
                        }
                    }
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Triggers")
        .toolbar {
            Button("Open plugins folder", systemImage: "folder", action: openPluginsFolder)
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

private struct PluginDetail: View {
    @Environment(RedcarEngine.self) private var engine
    let plugin: LoadedPlugin
    @State private var values: [String: String] = [:]
    @State private var saveError: String?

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

            if let m = plugin.manifest, !m.config.isEmpty {
                Section("Settings") {
                    ForEach(m.config) { field in
                        ConfigFieldEditor(field: field, value: binding(for: field.key))
                    }
                    HStack {
                        if let saveError { Text(saveError).foregroundStyle(.red) }
                        Spacer()
                        Button("Save") { save(m) }.keyboardShortcut(.defaultAction)
                    }
                }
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
        .onAppear(perform: loadValues)
    }

    private func binding(for key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func loadValues() {
        guard let m = plugin.manifest else { return }
        var v = engine.configStore.storedValues(for: m.id)
        for field in m.config where v[field.key] == nil {
            // Secrets are never shown; an empty box means "keep what's stored".
            if field.type != .secret, let d = field.defaultValue { v[field.key] = d }
        }
        values = v
    }

    private func save(_ m: PluginManifest) {
        var toSave = values
        for field in m.config where field.type == .secret && (toSave[field.key] ?? "").isEmpty {
            toSave[field.key] = nil
        }
        do {
            try engine.configStore.save(toSave, for: m)
            saveError = nil
            engine.registry.configChanged(plugin)
        } catch {
            saveError = error.localizedDescription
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
