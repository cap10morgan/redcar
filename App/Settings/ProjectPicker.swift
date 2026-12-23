import RedcarModel
import SwiftUI

/// Chooses one of a host's projects or a repository to clone, or adds a folder on the spot.
struct ProjectPicker: View {
    let host: HostModel
    /// A `Place` as text.
    @Binding var path: String
    /// Whether it can be left to Redcar, as in a trigger.
    var canBeFound = false
    @State private var isAdding = false
    @State private var isCloning = false

    private static let add = " add", clone = " clone"

    var body: some View {
        Picker("Project", selection: choice) {
            if canBeFound {
                Text("Finds the project each time").tag("")
                Divider()
            } else if path.isEmpty {
                Text("Choose a project").tag("")
            }
            ForEach(host.state.projects.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }) { Text($0.name).tag($0.path) }
            if let place = Place(path), !host.state.projects.contains(where: { $0.path == path }) { Text(place.name).tag(path) }
            Divider()
            Text("Add a Folder…").tag(Self.add)
            Text("Clone from GitHub…").tag(Self.clone)
        }
        .addsProject(to: host, isPresented: $isAdding) { path = $0 }
        .sheet(isPresented: $isCloning) {
            ProjectChooser(host: host, title: "Clone from GitHub", isOnlyGitHub: true) { place, _ in path = place.text }
        }
    }

    private var choice: Binding<String> {
        Binding { path } set: { value in
            switch value {
            case Self.add: isAdding = true
            case Self.clone: isCloning = true
            default: path = value
            }
        }
    }
}

extension View {
    /// Asks for a folder and adds it to `host`: an open panel for this Mac's own folders,
    /// a typed path for another Mac's.
    func addsProject(to host: HostModel, isPresented: Binding<Bool>, then done: @escaping (String) -> Void = { _ in }) -> some View {
        modifier(AddProject(host: host, isPresented: isPresented, done: done))
    }
}

private struct AddProject: ViewModifier {
    let host: HostModel
    @Binding var isPresented: Bool
    let done: (String) -> Void
    @State private var typed = ""
    /// Shown here because this may be inside a sheet, which would cover the window's own alert.
    @State private var problem: String?

    private var canBrowse: Bool {
        #if os(macOS)
        host.isLocal
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: Binding { isPresented && canBrowse } set: { isPresented = $0 }, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): add(url.path(percentEncoded: false))
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .alert("Add a project", isPresented: Binding { isPresented && !canBrowse } set: { isPresented = $0 }) {
                TextField("/Users/you/code/project", text: $typed)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Add") {
                    if !typed.withoutPadding.isEmpty { add(typed.withoutPadding) }
                    typed = ""
                }
                Button("Cancel", role: .cancel) { typed = "" }
            } message: {
                Text("Type the full path of a folder on \(host.state.host.name).")
            }
            .alert("That folder wasn’t added", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK") {}
            } message: {
                Text(problem ?? "")
            }
    }

    private func add(_ path: String) {
        Task { do { done(try await host.addProject(path)) } catch { problem = error.localizedDescription } }
    }
}
