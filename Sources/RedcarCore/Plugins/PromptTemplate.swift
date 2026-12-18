import Foundation

/// Minimal `{{path}}` substitution for action prompts and working directories.
///
/// Supported roots: `event.id`, `event.title`, `event.url`, `event.data.<path>`,
/// `config.<key>` and `plugin.id|name|version|dir`. Unknown paths render as an
/// empty string. Secret config values are never available here, so tokens
/// can't leak into a prompt or a transcript.
public struct PromptTemplate {
    public var event: PluginEvent
    public var config: [String: String]
    public var plugin: PluginManifest
    public var pluginDirectory: URL

    public init(event: PluginEvent, config: [String: String], plugin: PluginManifest, pluginDirectory: URL) {
        self.event = event
        self.config = config
        self.plugin = plugin
        self.pluginDirectory = pluginDirectory
    }

    public func render(_ template: String) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                out += rest[open.lowerBound...]
                return out
            }
            let key = afterOpen[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            out += lookup(key)
            rest = afterOpen[close.upperBound...]
        }
        out += rest
        return out
    }

    func lookup(_ key: String) -> String {
        let parts = key.split(separator: ".").map(String.init)
        guard let root = parts.first else { return "" }
        let tail = Array(parts.dropFirst())
        switch root {
        case "event":
            switch tail.first {
            case "id": return event.id
            case "title": return event.title
            case "url": return event.url ?? ""
            case "data": return event.data?.value(at: Array(tail.dropFirst()))?.templateText ?? ""
            default: return ""
            }
        case "config":
            guard tail.count == 1, let k = tail.first else { return "" }
            let isSecret = plugin.config.first { $0.key == k }?.type == .secret
            return isSecret ? "" : (config[k] ?? "")
        case "plugin":
            switch tail.first {
            case "id": return plugin.id
            case "name": return plugin.name
            case "version": return plugin.version
            case "dir": return pluginDirectory.path
            default: return ""
            }
        default:
            return ""
        }
    }
}

extension String {
    /// Expands a leading `~` to the user's home folder.
    var expandingTilde: String {
        guard hasPrefix("~") else { return self }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return home + dropFirst()
    }
}
