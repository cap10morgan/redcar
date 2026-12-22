import RedcarModel
import SwiftUI

/// Chooses one of a host's projects, or adds a folder on the spot.
struct ProjectPicker: View {
    let host: HostModel
    @Binding var path: String
    /// Leaving it open means the project that a pull request or issue belongs to.
    var findsItself = false
    @State private var isAdding = false

    private static let add = " add"

    var body: some View {
        Picker("Project", selection: choice) {
            if findsItself {
                Text("The one it belongs to").tag("")
                Divider()
            } else if path.isEmpty {
                Text("Choose a project").tag("")
            }
            ForEach(host.state.projects) { Text($0.name).tag($0.path) }
            if !path.isEmpty, !host.state.projects.contains(where: { $0.path == path }) {
                Text((path as NSString).lastPathComponent).tag(path)
            }
            Divider()
            Text("Add a Folder…").tag(Self.add)
        }
        .addsProject(to: host, isPresented: $isAdding) { path = $0 }
    }

    private var choice: Binding<String> {
        Binding { path } set: { value in
            if value == Self.add { isAdding = true } else { path = value }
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
        let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let before = Set(host.state.projects.map(\.path))
        Task {
            do {
                _ = try await host.perform(.addProject(path: path))
                // The host may settle on another folder, such as the top of the repository.
                done(host.state.projects.first { !before.contains($0.path) }?.path ?? path)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
