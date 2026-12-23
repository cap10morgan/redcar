import RedcarModel
import SwiftUI

/// What a click on a link does. Agents, tickets and web pages can put anything in one, so web pages
/// open, files are only shown in Finder, and nothing else happens.
enum LinkAction: Equatable {
    case open, reveal(String), nothing

    /// `folder` is where relative paths start. Nil if this device doesn't have the files.
    init(_ url: URL, folder: String?) {
        switch (url.scheme?.lowercased(), folder) {
        case ("https", _), ("http", _), ("mailto", _): self = .open
        case (nil, let folder?), ("file", let folder?):
            self = .reveal(URL(filePath: url.path(percentEncoded: false), relativeTo: URL(filePath: folder, directoryHint: .isDirectory)).path)
        default: self = .nothing
        }
    }
}

/// The folder an agent's links start from, if it is on this Mac.
struct LinkFolder: Equatable {
    fileprivate let path: String
    fileprivate let host: HostModel

    @MainActor init?(_ agent: Agent, on host: HostModel) {
        #if os(macOS)
        guard host.isLocal, let folder = agent.folder else { return nil }
        path = folder
        self.host = host
        #else
        return nil
        #endif
    }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.path == b.path && a.host === b.host }
}

extension EnvironmentValues {
    @Entry var linkFolder: LinkFolder?
}

/// Part of `MarkdownText`, so no place can show an agent's links without it.
struct SafeLinks: ViewModifier {
    @Environment(\.linkFolder) private var folder

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            switch LinkAction(url, folder: folder?.path) {
            case .open: return .systemAction
            case .nothing: return .discarded
            case .reveal(let path):
                #if os(macOS)
                do { try LocalActions.reveal(path) } catch { folder?.host.problem = error.localizedDescription }
                #endif
                return .handled
            }
        })
    }
}
