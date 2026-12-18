import Foundation

/// The contents of a plugin's `plugin.json`.
///
/// A plugin is a folder inside the plugins directory. The folder holds a
/// `plugin.json` manifest and whatever scripts or binaries its trigger runs.
/// See `docs/plugin-format.md` for the full contract.
public struct PluginManifest: Codable, Equatable, Sendable {
    /// Manifest format version. Only `1` exists today.
    public var schemaVersion: Int
    /// Stable, unique id: lowercase letters, digits and dashes.
    public var id: String
    public var name: String
    public var version: String
    public var description: String?
    public var author: String?
    /// An SF Symbol name, or an image file in the plugin folder (`icon.png`, `icon.pdf`).
    public var icon: String?
    /// The tool the trigger mainly works with ("Jira", "GitHub"). Triggers are grouped by it.
    public var category: String?
    /// The tool's logo: an image file in the plugin folder, shown beside the category name.
    /// Shipping it in the plugin keeps service-specific assets out of the app.
    public var categoryIcon: String?
    public var config: [ConfigField]
    /// How to sign in to the category's service. Shared by the category: the first plugin
    /// that declares it wins.
    public var login: Login?
    public var trigger: Trigger
    public var action: Action

    public init(
        schemaVersion: Int = 1,
        id: String,
        name: String,
        version: String,
        description: String? = nil,
        author: String? = nil,
        icon: String? = nil,
        category: String? = nil,
        categoryIcon: String? = nil,
        config: [ConfigField] = [],
        login: Login? = nil,
        trigger: Trigger,
        action: Action
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.icon = icon
        self.category = category
        self.categoryIcon = categoryIcon
        self.config = config
        self.login = login
        self.trigger = trigger
        self.action = action
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, version, description, author, icon, category, categoryIcon, config, login, trigger, action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "0.0.0"
        description = try c.decodeIfPresent(String.self, forKey: .description)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        categoryIcon = try c.decodeIfPresent(String.self, forKey: .categoryIcon)
        config = try c.decodeIfPresent([ConfigField].self, forKey: .config) ?? []
        login = try c.decodeIfPresent(Login.self, forKey: .login)
        trigger = try c.decode(Trigger.self, forKey: .trigger)
        action = try c.decode(Action.self, forKey: .action)
    }

    // MARK: - Config

    public struct ConfigField: Codable, Equatable, Sendable, Identifiable {
        public enum FieldType: String, Codable, Sendable {
            case string, secret, number, bool, path
        }

        public var key: String
        public var label: String
        public var type: FieldType
        public var required: Bool
        public var defaultValue: String?
        public var help: String?
        /// Shared by every plugin in the same category and edited in that category's
        /// settings, so one GitHub token serves all GitHub triggers.
        public var shared: Bool

        public var id: String { key }

        public init(key: String, label: String, type: FieldType = .string, required: Bool = false, defaultValue: String? = nil, help: String? = nil, shared: Bool = false) {
            self.key = key
            self.label = label
            self.type = type
            self.required = required
            self.defaultValue = defaultValue
            self.help = help
            self.shared = shared
        }

        enum CodingKeys: String, CodingKey {
            case key, label, type, required, help, shared
            case defaultValue = "default"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? key
            type = try c.decodeIfPresent(FieldType.self, forKey: .type) ?? .string
            required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
            help = try c.decodeIfPresent(String.self, forKey: .help)
            shared = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? false
            // Accept "default": "x" | 3 | true, and keep it as a string.
            if let s = try? c.decodeIfPresent(String.self, forKey: .defaultValue) {
                defaultValue = s
            } else if let b = try? c.decodeIfPresent(Bool.self, forKey: .defaultValue) {
                defaultValue = b ? "true" : "false"
            } else if let d = try? c.decodeIfPresent(Double.self, forKey: .defaultValue) {
                defaultValue = d.rounded() == d ? String(Int(d)) : String(d)
            } else {
                defaultValue = nil
            }
        }
    }

    // MARK: - Login

    /// Signs in with a single button, so users don't copy tokens around. Both commands
    /// run like a trigger (plugin folder, config env) but non-interactively.
    public struct Login: Codable, Equatable, Sendable {
        /// Signs in, usually by opening the browser. Exit 0 means signed in.
        public var command: [String]
        /// Exits 0 when signed in; its first stdout line is shown ("Signed in as wes").
        public var check: [String]?
        /// Run `command` in a Terminal window, for CLIs whose web login needs a real TTY.
        /// Redcar then polls `check` until it passes.
        public var terminal: Bool

        public init(command: [String], check: [String]? = nil, terminal: Bool = false) {
            self.command = command
            self.check = check
            self.terminal = terminal
        }

        enum CodingKeys: String, CodingKey { case command, check, terminal }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            command = try c.decode([String].self, forKey: .command)
            check = try c.decodeIfPresent([String].self, forKey: .check)
            terminal = try c.decodeIfPresent(Bool.self, forKey: .terminal) ?? false
        }
    }

    // MARK: - Trigger

    public struct Trigger: Codable, Equatable, Sendable {
        public enum Mode: String, Codable, Sendable {
            /// Run the command every `intervalSeconds`; it prints events and exits.
            case poll
            /// Start the command once and keep it running; it prints events as they happen.
            case stream
        }

        /// argv. A first element starting with `./` is resolved inside the plugin folder;
        /// anything else is looked up on PATH.
        public var command: [String]
        public var mode: Mode
        /// Poll interval. Ignored for `stream`. Minimum 15.
        public var intervalSeconds: Int
        /// Poll runs taking longer than this are killed.
        public var timeoutSeconds: Int
        /// When false (the default), events seen on the plugin's very first run are
        /// recorded as already seen instead of firing, so installing a plugin does
        /// not start a Claude run for every open PR or ticket.
        public var fireOnFirstRun: Bool

        public init(command: [String], mode: Mode = .poll, intervalSeconds: Int = 120, timeoutSeconds: Int = 60, fireOnFirstRun: Bool = false) {
            self.command = command
            self.mode = mode
            self.intervalSeconds = intervalSeconds
            self.timeoutSeconds = timeoutSeconds
            self.fireOnFirstRun = fireOnFirstRun
        }

        enum CodingKeys: String, CodingKey {
            case command, mode, intervalSeconds, timeoutSeconds, fireOnFirstRun
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let argv = try? c.decode([String].self, forKey: .command) {
                command = argv
            } else {
                command = [try c.decode(String.self, forKey: .command)]
            }
            mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .poll
            intervalSeconds = try max(15, c.decodeIfPresent(Int.self, forKey: .intervalSeconds) ?? 120)
            timeoutSeconds = try max(1, c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 60)
            fireOnFirstRun = try c.decodeIfPresent(Bool.self, forKey: .fireOnFirstRun) ?? false
        }
    }

    // MARK: - Action

    /// What Redcar asks Claude Code to do when the trigger fires.
    public struct Action: Codable, Equatable, Sendable {
        /// Prompt template. `{{event.title}}`, `{{event.url}}`, `{{event.data.some.path}}`,
        /// `{{config.key}}` (never secrets) and `{{plugin.name}}` are substituted.
        public var prompt: String
        /// Folder Claude Code runs in. Templated like `prompt`; `~` is expanded.
        public var workingDirectory: String
        /// Passed to `claude --allowedTools`.
        public var allowedTools: [String]
        /// Passed to `claude --permission-mode` when set (e.g. `acceptEdits`, `auto`, `plan`).
        public var permissionMode: String?
        /// Passed to `claude --model` when set.
        public var model: String?
        /// Passed to `claude --append-system-prompt` when set.
        public var appendSystemPrompt: String?
        /// When false (the default), a fired event waits in the inbox until the user clicks Run.
        public var autoRun: Bool
        /// Extra environment for the Claude session, e.g. pointing `gh` at the plugin's own
        /// login. Values are templated like `prompt`; a leading `~` is expanded.
        public var env: [String: String]

        public init(prompt: String, workingDirectory: String, allowedTools: [String] = [], permissionMode: String? = nil, model: String? = nil, appendSystemPrompt: String? = nil, autoRun: Bool = false, env: [String: String] = [:]) {
            self.prompt = prompt
            self.workingDirectory = workingDirectory
            self.allowedTools = allowedTools
            self.permissionMode = permissionMode
            self.model = model
            self.appendSystemPrompt = appendSystemPrompt
            self.autoRun = autoRun
            self.env = env
        }

        enum CodingKeys: String, CodingKey {
            case prompt, workingDirectory, allowedTools, permissionMode, model, appendSystemPrompt, autoRun, env
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            prompt = try c.decode(String.self, forKey: .prompt)
            workingDirectory = try c.decode(String.self, forKey: .workingDirectory)
            allowedTools = try c.decodeIfPresent([String].self, forKey: .allowedTools) ?? []
            permissionMode = try c.decodeIfPresent(String.self, forKey: .permissionMode)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            appendSystemPrompt = try c.decodeIfPresent(String.self, forKey: .appendSystemPrompt)
            autoRun = try c.decodeIfPresent(Bool.self, forKey: .autoRun) ?? false
            env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        }
    }
}

// MARK: - Loading and validation

public enum ManifestError: Error, Equatable, CustomStringConvertible {
    case missing(path: String)
    case unreadable(path: String, reason: String)
    case invalid([String])

    public var description: String {
        switch self {
        case .missing(let p): return "No plugin.json in \(p)"
        case .unreadable(let p, let r): return "Could not read \(p): \(r)"
        case .invalid(let problems): return problems.joined(separator: "; ")
        }
    }
}

extension PluginManifest {
    public static let fileName = "plugin.json"
    public static let otherCategory = "Other"

    /// `category`, or "Other" when it's missing or blank.
    public var categoryName: String {
        let c = category?.trimmingCharacters(in: .whitespaces) ?? ""
        return c.isEmpty ? Self.otherCategory : c
    }
    public static let supportedSchemaVersion = 1

    public static func load(fromPluginDirectory dir: URL) throws -> PluginManifest {
        let url = dir.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ManifestError.missing(path: dir.path)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ManifestError.unreadable(path: url.path, reason: error.localizedDescription)
        }
        let manifest: PluginManifest
        do {
            manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        } catch let DecodingError.keyNotFound(key, ctx) {
            throw ManifestError.invalid(["missing \"\(Self.path(ctx.codingPath + [key]))\""])
        } catch let DecodingError.typeMismatch(_, ctx) {
            throw ManifestError.invalid(["wrong type at \"\(Self.path(ctx.codingPath))\""])
        } catch let DecodingError.dataCorrupted(ctx) {
            throw ManifestError.invalid(["bad value at \"\(Self.path(ctx.codingPath))\": \(ctx.debugDescription)"])
        } catch {
            throw ManifestError.invalid(["\(error)"])
        }
        let problems = manifest.validate()
        if !problems.isEmpty { throw ManifestError.invalid(problems) }
        return manifest
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
    }

    /// Returns human-readable problems; empty means valid.
    public func validate() -> [String] {
        var problems: [String] = []
        if schemaVersion > Self.supportedSchemaVersion {
            problems.append("schemaVersion \(schemaVersion) is newer than this app supports (\(Self.supportedSchemaVersion))")
        }
        let idOK = !id.isEmpty && id.allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }
        if !idOK { problems.append("id must be lowercase letters, digits and dashes") }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("name is empty") }
        if trigger.command.isEmpty || trigger.command[0].isEmpty { problems.append("trigger.command is empty") }
        if action.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("action.prompt is empty") }
        if action.workingDirectory.isEmpty { problems.append("action.workingDirectory is empty") }
        var seen = Set<String>()
        for field in config {
            if !seen.insert(field.key).inserted { problems.append("config key \"\(field.key)\" is repeated") }
            let keyOK = !field.key.isEmpty && field.key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            if !keyOK { problems.append("config key \"\(field.key)\" must be letters, digits and underscores") }
        }
        return problems
    }
}
