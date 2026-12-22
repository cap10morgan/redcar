import RedcarModel
import SwiftUI

/// A host's projects and what to run in each new worktree.
struct ProjectsForm: View {
    let host: HostModel
    @State private var isAdding = false

    var body: some View {
        Form {
            Section {
                if host.state.projects.isEmpty {
                    Text("Add the folders you want agents to work in.").foregroundStyle(.secondary)
                }
                ForEach(host.state.projects) { ProjectRow(host: host, project: $0) }
                Button("Add a Folder…") { isAdding = true }
            } footer: {
                Text("Agents work in these folders on \(host.state.host.name). Removing one here leaves the folder and its files alone.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .addsProject(to: host, isPresented: $isAdding)
    }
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
            Text("The folder stays where it is. Triggers that use it will need another project.")
        }
    }

    private func save() {
        var project = project
        project.setupScript = script
        host.run(.saveProject(project))
    }
}
