import RedcarModel
import SwiftUI

/// A host's projects and what to run in each new worktree.
struct ProjectsForm: View {
    let host: HostModel
    @State private var isAdding = false
    @State private var isChoosingCloneFolder = false

    var body: some View {
        Form {
            Section {
                if host.state.projects.isEmpty {
                    Text("None yet, and none are needed. Redcar adds the ones it uses.").foregroundStyle(.secondary)
                }
                ForEach(host.state.projects) { ProjectRow(host: host, project: $0) }
                Button("Add a Folder…") { isAdding = true }
            } footer: {
                Text("Triggers find the project they need by themselves. Listing yours helps Redcar choose the right one.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent {
                    // Like all settings, it is up to the Mac itself.
                    if host.isLocal {
                        if host.state.settings.cloneFolder != nil { Button("Next to the Others") { host.setting(\.cloneFolder).wrappedValue = nil } }
                        Button("Choose…") { isChoosingCloneFolder = true }
                    }
                } label: {
                    Text("New clones go")
                    Text(host.state.settings.cloneFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? PlaceWords.usualCloneFolder(hasProjects: !host.state.projects.isEmpty)).textSelection(.enabled)
                }
                .fileImporter(isPresented: $isChoosingCloneFolder, allowedContentTypes: [.folder]) { result in
                    if case .success(let url) = result { host.setting(\.cloneFolder).wrappedValue = url.path(percentEncoded: false).withoutLastSlash }
                }
            } footer: {
                Text("Redcar clones a repository from GitHub when an agent needs it and it isn’t on \(host.here). It asks first if the repository isn’t one of yours.\(host.isLocal ? "" : " You can change this at \(host.state.host.name) itself.")")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .addsProject(to: host, isPresented: $isAdding)
    }
}

extension String {
    /// A folder's path as Redcar keeps it. The system's dialogs end it with a slash.
    var withoutLastSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}

private struct ProjectRow: View {
    let host: HostModel
    let project: Project
    @State private var isOpen = false
    @State private var script = ""
    @State private var isRemoving = false

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            if project.isGitRepository, !host.isLocal {
                // It runs with nobody asked, so the Mac takes it from nobody else.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Setup script")
                    if project.setupScript.isEmpty {
                        Text("None").foregroundStyle(.secondary)
                    } else {
                        Text(project.setupScript).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    Text("You can change this at \(host.state.host.name) itself.").font(.footnote).foregroundStyle(.secondary)
                }
            } else if project.isGitRepository {
                WideField("Setup script", text: $script, prompt: "npm install", isCode: true, isWhole: true) {
                    Text("Runs in each new worktree before its agent starts.")
                }
                Button("Save Script", action: save).disabled(script == project.setupScript)
            } else {
                Text("Not a git repository, so agents work in the folder itself.").foregroundStyle(.secondary)
            }
            Button("Remove Project…", role: .destructive) { isRemoving = true }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name)
                Text((project.path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(project.path)
            }
        }
        .onChange(of: project.setupScript, initial: true) { script = project.setupScript }
        .confirmationDialog("Remove \(project.name) from Redcar?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { host.run(.removeProject(path: project.path)) }
        } message: {
            Text("The folder stays where it is. It’s listed again when an agent works there.")
        }
    }

    private func save() {
        var project = project
        project.setupScript = script
        host.run(.saveProject(project))
    }
}
