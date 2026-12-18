import Foundation
import Observation

/// One plugin folder, loaded or not.
@Observable
public final class LoadedPlugin: Identifiable {
    /// Folder name. Equals `manifest.id` for a valid plugin.
    public let folderName: String
    public let directory: URL
    public internal(set) var manifest: PluginManifest?
    /// Why the plugin isn't running: a bad manifest, missing config, duplicate id...
    public internal(set) var problem: String?
    public internal(set) var missingConfig: [PluginManifest.ConfigField] = []
    public internal(set) var triggerStatus: TriggerStatus = .idle
    public internal(set) var lastEventAt: Date?
    /// Recent stderr and Redcar notes for this plugin, newest last.
    public internal(set) var log: [String] = []
    public var enabled: Bool = true

    var supervisor: TriggerSupervisor?
    var fingerprint: String = ""

    public var id: String { manifest?.id ?? folderName }
    public var displayName: String { manifest?.name ?? folderName }
    /// `icon` as an image file inside the plugin folder, or nil when it's an SF Symbol name.
    public var iconFile: URL? { file(named: manifest?.icon) }
    public var categoryIconFile: URL? { file(named: manifest?.categoryIcon) }

    /// Only files that exist and stay inside the plugin folder.
    func file(named name: String?) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        let url = directory.appendingPathComponent(name).standardizedFileURL
        guard url.path.hasPrefix(directory.standardizedFileURL.path + "/"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    public var category: String { manifest?.categoryName ?? PluginManifest.otherCategory }
    public var isRunning: Bool { supervisor != nil }

    init(folderName: String, directory: URL) {
        self.folderName = folderName
        self.directory = directory
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }
}

/// Watches the plugins folder and keeps one `TriggerSupervisor` running per valid,
/// enabled, fully-configured plugin. Adding, editing or deleting a plugin folder takes
/// effect without restarting the app.
@MainActor
@Observable
public final class PluginRegistry {
    public let paths: RedcarPaths
    public let configStore: ConfigStore
    public private(set) var plugins: [LoadedPlugin] = []
    /// Sign-in state per category that declares a login. Missing means not checked yet.
    public private(set) var loginStatus: [String: ServiceLogin.Status] = [:]
    /// Categories whose Log in is running, and what it has printed.
    public private(set) var signingIn: Set<String> = []
    public private(set) var loginOutput: [String: [String]] = [:]
    /// Bumped when a login fills in settings, so open settings forms reload.
    public private(set) var configRevision = 0

    /// Called on the main actor for every new event from any plugin.
    @ObservationIgnored public var onEvent: ((LoadedPlugin, PluginEvent) -> Void)?

    @ObservationIgnored private var watcher: DirectoryWatcher?

    public init(paths: RedcarPaths, configStore: ConfigStore) {
        self.paths = paths
        self.configStore = configStore
    }

    /// Safe to call more than once (each new window calls it).
    public func start() {
        guard watcher == nil else { return }
        try? paths.createAll()
        reload()
        let w = DirectoryWatcher(directory: paths.plugins) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
        w.start()
        watcher = w
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
        for p in plugins { stopTrigger(p) }
    }

    /// Plugins grouped by category, categories by name with "Other" last.
    public var categories: [(name: String, icon: URL?, plugins: [LoadedPlugin])] {
        Dictionary(grouping: plugins, by: \.category)
            .map { name, members in
                let sorted = members.sorted { $0.displayName < $1.displayName }
                // Any member's logo will do; they all name the same tool.
                return (name: name, icon: sorted.lazy.compactMap(\.categoryIconFile).first, plugins: sorted)
            }
            .sorted { a, b in
                let other = PluginManifest.otherCategory
                if (a.name == other) != (b.name == other) { return b.name == other }
                // "Jira" and "jira" tie when case is ignored; break it so the order is stable.
                let order = a.name.localizedCaseInsensitiveCompare(b.name)
                return order == .orderedSame ? a.name < b.name : order == .orderedAscending
            }
    }

    /// The shared settings of a category: every `shared` field its plugins declare, once per key.
    public func sharedFields(category: String) -> [PluginManifest.ConfigField] {
        var seen = Set<String>()
        return plugins.filter { $0.category == category }
            .flatMap { $0.manifest?.config ?? [] }
            .filter { $0.shared && seen.insert($0.key).inserted }
    }

    public func saveShared(_ values: [String: String], category: String) throws {
        try configStore.saveShared(values, fields: sharedFields(category: category), category: category)
        restart(category: category)
    }

    /// The category's sign-in, from the first of its plugins that declares one.
    public func login(category: String) -> ServiceLogin.Context? {
        for p in plugins where p.category == category {
            guard let m = p.manifest, let login = m.login else { continue }
            let env = TriggerSupervisor.environment(
                manifest: m, pluginDirectory: p.directory,
                stateDirectory: paths.stateDirectory(for: m.id),
                config: configStore.resolvedValues(for: m)
            )
            return ServiceLogin.Context(login: login, pluginDirectory: p.directory, environment: env)
        }
        return nil
    }

    /// Saves settings a login discovered into every plugin of the category that declares
    /// them: shared keys once for the category, others per plugin. Undeclared keys and
    /// secrets are ignored, so a login script can't plant credentials. Restarts the category.
    /// With `onlyEmpty`, values the user (or an earlier login) already set are kept.
    /// Returns whether anything changed; nothing restarts otherwise.
    @discardableResult
    public func applyDiscovered(_ found: [String: String], category: String, onlyEmpty: Bool = false) throws -> Bool {
        let members = plugins.filter { $0.category == category }
        let sharedStored = configStore.storedValues(owner: ConfigStore.categoryOwner(category))
        func keep(_ key: String, stored: [String: String]) -> Bool {
            guard let v = found[key], !v.isEmpty else { return false }
            let current = stored[key] ?? ""
            return current != v && (!onlyEmpty || current.isEmpty)
        }
        var values: [String: String] = [:]
        for field in sharedFields(category: category) where keep(field.key, stored: sharedStored) {
            values[field.key] = found[field.key]
        }
        for p in members {
            guard let m = p.manifest else { continue }
            let stored = configStore.storedValues(owner: m.id)
            for field in m.config where !field.shared && keep(field.key, stored: stored) {
                values[field.key] = found[field.key]
            }
        }
        guard !values.isEmpty else { return false }
        let shared = sharedFields(category: category).filter { $0.type != .secret }
        if shared.contains(where: { values[$0.key] != nil }) {
            try configStore.saveShared(values, fields: shared, category: category)
        }
        for p in members {
            guard let m = p.manifest else { continue }
            let stored = configStore.storedValues(owner: m.id)
            let own = m.config.filter { !$0.shared && $0.type != .secret && keep($0.key, stored: stored) }
            guard !own.isEmpty else { continue }
            var only = m
            only.config = own
            try configStore.save(values, for: only)
        }
        configRevision += 1
        restart(category: category)
        return true
    }

    /// False only when the category has a login and its check says signed out. Triggers in
    /// such a category don't run, and the Triggers screen offers Log in instead.
    public func isSignedIn(category: String) -> Bool {
        if case .signedOut = loginStatus[category] { return false }
        return true
    }

    /// Runs the category's check, fills empty settings it reports, and starts or stops the
    /// category's triggers when the answer changes.
    public func refreshLogin(category: String) async {
        guard let ctx = login(category: category) else {
            loginStatus[category] = nil
            return
        }
        let wasSignedIn = isSignedIn(category: category)
        let (status, found) = await ServiceLogin.checkAndDiscover(ctx)
        loginStatus[category] = status
        let changed = (try? applyDiscovered(found, category: category, onlyEmpty: true)) ?? false
        if !changed && wasSignedIn != isSignedIn(category: category) { restart(category: category) }
    }

    /// The Log in button: runs the login, saves what it discovered, re-checks.
    public func logIn(category: String) async {
        guard let ctx = login(category: category), !signingIn.contains(category) else { return }
        signingIn.insert(category)
        loginOutput[category] = []
        let (ok, discovered) = await ServiceLogin.login(ctx) { [weak self] line in
            Task { @MainActor in self?.loginOutput[category, default: []].append(line) }
        }
        if ok { _ = try? applyDiscovered(discovered, category: category) }
        await refreshLogin(category: category)
        if ok, case .unknown = loginStatus[category] { loginStatus[category] = .signedIn("Signed in") }
        signingIn.remove(category)
    }

    /// Whether the category's login can sign out, so the dialog offers Log out.
    public func canLogOut(category: String) -> Bool {
        login(category: category)?.login.logout != nil
    }

    /// The Log out button: forgets the sign-in, then re-checks, which stops the triggers.
    /// Settings the login discovered (site, email) stay, so logging in again is quicker.
    public func logOut(category: String) async {
        guard let ctx = login(category: category), !signingIn.contains(category) else { return }
        signingIn.insert(category)
        loginOutput[category] = []
        if !(await ServiceLogin.logout(ctx)) {
            loginOutput[category] = ["Couldn't log out of \(category)."]
        }
        await refreshLogin(category: category)
        signingIn.remove(category)
    }

    /// Restarts a category's triggers, e.g. after signing in.
    public func restart(category: String) {
        for p in plugins where p.category == category { configChanged(p) }
    }

    public func plugin(id: String) -> LoadedPlugin? {
        plugins.first { $0.id == id }
    }

    /// Re-scan the plugins folder. Unchanged plugins keep running untouched.
    public func reload() {
        let fm = FileManager.default
        let folders = ((try? fm.contentsOfDirectory(at: paths.plugins, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var next: [LoadedPlugin] = []
        var claimedIDs = Set<String>()
        for dir in folders {
            let name = dir.lastPathComponent
            let existing = plugins.first { $0.folderName == name }
            let print = Self.fingerprint(of: dir)
            let plugin = existing ?? LoadedPlugin(folderName: name, directory: dir)
            if existing == nil { plugin.enabled = !disabledIDs().contains(name) }
            if existing == nil || existing?.fingerprint != print {
                stopTrigger(plugin)
                plugin.fingerprint = print
                load(plugin)
                if existing != nil { plugin.appendLog("Reloaded after a change on disk") }
            }
            if let m = plugin.manifest {
                if !claimedIDs.insert(m.id).inserted {
                    stopTrigger(plugin)
                    plugin.problem = "Another plugin already uses id \"\(m.id)\""
                }
            }
            next.append(plugin)
        }
        for old in plugins where !next.contains(where: { $0 === old }) {
            stopTrigger(old)
        }
        plugins = next
        for p in plugins where p.supervisor == nil && p.problem == nil { startIfReady(p) }
        // Check sign-in for categories seen for the first time.
        for category in Set(plugins.map(\.category)) where loginStatus[category] == nil && login(category: category) != nil {
            Task { await refreshLogin(category: category) }
        }
    }

    /// Call after the user edits a plugin's settings.
    public func configChanged(_ plugin: LoadedPlugin) {
        stopTrigger(plugin)
        startIfReady(plugin)
    }

    public func setEnabled(_ enabled: Bool, for plugin: LoadedPlugin) {
        plugin.enabled = enabled
        var off = disabledIDs()
        if enabled { off.remove(plugin.folderName) } else { off.insert(plugin.folderName) }
        try? JSONEncoder().encode(off.sorted()).write(to: disabledFile, options: .atomic)
        if enabled { startIfReady(plugin) } else { stopTrigger(plugin); plugin.triggerStatus = .stopped }
    }

    public func pollNow(_ plugin: LoadedPlugin) { plugin.supervisor?.pollNow() }

    public func resetSeen(_ plugin: LoadedPlugin) { plugin.supervisor?.resetSeen() }

    // MARK: - Internals

    private func load(_ plugin: LoadedPlugin) {
        plugin.problem = nil
        plugin.manifest = nil
        do {
            let m = try PluginManifest.load(fromPluginDirectory: plugin.directory)
            plugin.manifest = m
            if m.id != plugin.folderName {
                plugin.appendLog("Note: folder name \"\(plugin.folderName)\" differs from id \"\(m.id)\"")
            }
        } catch {
            plugin.problem = "\(error)"
            plugin.triggerStatus = .idle
            plugin.appendLog("Could not load: \(error)")
        }
    }

    /// Switched-off triggers, remembered across launches.
    private var disabledFile: URL { paths.config.appendingPathComponent("disabled.json") }

    private func disabledIDs() -> Set<String> {
        guard let data = try? Data(contentsOf: disabledFile),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    private func startIfReady(_ plugin: LoadedPlugin) {
        guard plugin.enabled, plugin.supervisor == nil, let m = plugin.manifest else { return }
        guard isSignedIn(category: plugin.category) else {
            plugin.triggerStatus = .idle
            return
        }
        plugin.missingConfig = configStore.missingRequired(for: m)
        guard plugin.missingConfig.isEmpty else {
            plugin.triggerStatus = .idle
            return
        }
        let sup = TriggerSupervisor(
            manifest: m,
            pluginDirectory: plugin.directory,
            stateDirectory: paths.stateDirectory(for: m.id),
            config: configStore.resolvedValues(for: m)
        )
        sup.onEvent = { [weak self, weak plugin, weak sup] event in
            Task { @MainActor in
                guard let self, let plugin, let sup, plugin.supervisor === sup else { return }
                plugin.lastEventAt = Date()
                self.onEvent?(plugin, event)
            }
        }
        sup.onLog = { [weak plugin] line in
            Task { @MainActor in plugin?.appendLog(line) }
        }
        sup.onStatus = { [weak plugin, weak sup] status in
            Task { @MainActor in
                guard let plugin, plugin.supervisor === sup || status == .stopped else { return }
                plugin.triggerStatus = status
            }
        }
        plugin.supervisor = sup
        sup.start()
    }

    private func stopTrigger(_ plugin: LoadedPlugin) {
        plugin.supervisor?.stop()
        plugin.supervisor = nil
    }

    /// Changes whenever any file in the plugin folder is added, removed or modified.
    static func fingerprint(of dir: URL) -> String {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) else { return "" }
        var parts: [String] = []
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let rel = String(url.path.dropFirst(dir.path.count))
            parts.append("\(rel)|\(v.fileSize ?? 0)|\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)")
        }
        return parts.sorted().joined(separator: "\n")
    }
}
