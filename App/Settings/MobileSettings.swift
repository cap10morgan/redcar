#if os(iOS)
import RedcarModel
import SwiftUI

/// What applies on an iPhone or iPad. Accounts and defaults belong to each Mac and are only shown.
struct MobileSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Notification Settings") { open(UIApplication.openNotificationSettingsURLString) }
                    Button("Local Network Permission") { open(UIApplication.openSettingsURLString) }
                } header: {
                    Text(UIDevice.current.userInterfaceIdiom == .pad ? "This iPad" : "This iPhone")
                } footer: {
                    Text("Redcar can tell you about agents while it is open or was used recently, not on a device that has been locked for a while.")
                }
                ForEach(model.hosts) { host in
                    Section {
                        ServiceStatusRow(host: host, service: .claude, showsName: true)
                        ServiceStatusRow(host: host, service: .github, showsName: true)
                        ServiceStatusRow(host: host, service: .jira, showsName: true)
                        NavigationLink {
                            ProjectsForm(host: host)
                                .navigationTitle("Projects")
                                .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            LabeledContent("Projects", value: host.state.projects.count, format: .number)
                        }
                    } header: {
                        Text(host.state.host.name)
                    } footer: {
                        Text("To sign in or change how agents start, open Settings in Redcar on \(host.state.host.name).")
                    }
                }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Section { LabeledContent("Redcar", value: version) }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.carRedFill) }
            }
        }
        .showsProblem(of: model.hosts.first { $0.problem != nil })
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { openURL(url) }
    }
}
#endif
