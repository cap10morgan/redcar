#if os(macOS)
import RedcarEngine
import RedcarModel
import ServiceManagement
import SwiftUI
import UserNotifications

enum SettingsTab: String {
    static let key = "settingsTab"
    case general, claude, github, jira, projects, devices
}

/// Opens the Settings window on one of its tabs.
struct SettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.key) private var shown = SettingsTab.general
    let title: String
    let tab: SettingsTab

    init(_ title: String, tab: SettingsTab) {
        self.title = title
        self.tab = tab
    }

    var body: some View {
        Button(title) {
            shown = tab
            openSettings()
        }
    }
}

/// The Mac's Settings window. It always changes this Mac, never a remote one.
struct MacSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsTab.key) private var tab = SettingsTab.general

    var body: some View {
        if let host = model.localHost {
            TabView(selection: $tab) {
                Tab("General", systemImage: "gearshape", value: .general) { GeneralForm(host: host) }
                Tab("Claude", systemImage: "bubble.left.and.text.bubble.right", value: .claude) { ClaudeForm(host: host) }
                Tab("GitHub", systemImage: "arrow.triangle.pull", value: .github) { GitHubForm(host: host) }
                Tab("Jira", systemImage: "ticket", value: .jira) { JiraForm(host: host) }
                Tab("Projects", systemImage: "folder", value: .projects) { ProjectsForm(host: host) }
                Tab("Devices", systemImage: "laptopcomputer.and.iphone", value: .devices) { DevicesForm() }
            }
            .frame(width: 560, height: 480)
            .showsProblem(of: host)
        } else {
            ProgressView("Starting Redcar…").frame(width: 560, height: 480)
        }
    }
}

private struct GeneralForm: View {
    let host: HostModel
    @Environment(\.scenePhase) private var phase
    @State private var login = SMAppService.mainApp.status
    @State private var loginProblem: String?
    @State private var notifications: UNAuthorizationStatus?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(host.state.settings.maxWorkingAgents, format: .number).monospacedDigit()
                    Stepper("Agents working at once", value: host.setting(\.maxWorkingAgents), in: 1...16).labelsHidden()
                } label: {
                    Text("Agents working at once")
                    Text("Others wait in the queue until one is done.")
                }
                Picker("Check Jira and GitHub every", selection: host.setting(\.checkEverySeconds)) {
                    ForEach(Set([30, 60, 120, 300, 900, host.state.settings.checkEverySeconds]).sorted(), id: \.self) {
                        Text(Trigger.Condition.interval($0)).tag($0)
                    }
                }
            }
            Section {
                Toggle(isOn: Binding { login == .enabled || login == .requiresApproval } set: { setLogin($0) }) {
                    Text("Open at login")
                    Text("Triggers only fire while Redcar is open.")
                }
                if login == .requiresApproval {
                    LabeledContent("macOS needs you to allow this in Login Items.") {
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let loginProblem {
                    ProblemLabel(loginProblem)
                }
            }
            Section {
                LabeledContent {
                    Link("Notification Settings…", destination: Self.notificationSettings)
                        .buttonStyle(.bordered)
                } label: {
                    Text("Notifications")
                    Text(notificationWords)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: phase) {
            login = SMAppService.mainApp.status
            notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }

    private static let notificationSettings: URL = {
        let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        return URL(string: "\(page)?id=\(Bundle.main.bundleIdentifier ?? "")") ?? URL(filePath: "/System/Applications/System Settings.app")
    }()

    private var notificationWords: String {
        switch notifications {
        case .denied: "Off. You won’t be told when an agent needs you."
        case .authorized, .provisional: "On. You are told when an agent needs you, finishes or fails."
        default: "Redcar asks when there is something to tell you about."
        }
    }

    private func setLogin(_ isOn: Bool) {
        loginProblem = nil
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginProblem = "Couldn’t change this. \(error.localizedDescription)"
        }
        login = SMAppService.mainApp.status
    }
}

private struct ClaudeForm: View {
    let host: HostModel
    @State private var path = ""
    @State private var found: String?
    @State private var isChoosing = false

    var body: some View {
        Form {
            Section {
                ServiceStatusRow(host: host, service: .claude)
                LabeledContent {
                    if !host.state.settings.claudePath.isEmpty { Button("Find It Automatically") { save("") } }
                    Button("Choose…") { isChoosing = true }
                } label: {
                    Text(host.state.settings.claudePath.isEmpty ? "Found automatically" : "Location")
                    Text(location).textSelection(.enabled)
                }
            } footer: {
                Text("Agents use your own Claude Code, with its sign-in, settings, skills and MCP servers.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Toggle(isOn: host.setting(\.resumesAfterLimit)) {
                    Text("Carry on after a usage limit")
                    Text("Agents stopped by Claude’s usage limit resume by themselves when it ends.")
                }
            }
            Section("New agents start with") {
                ModelField(model: host.setting(\.defaultModel))
                EffortField(effort: host.setting(\.defaultEffort))
                PermissionModeField(mode: host.setting(\.defaultPermissionMode))
                Toggle(isOn: host.setting(\.defaultUsesWorktree)) {
                    Text("Own worktree")
                    Text("Works in a separate folder on a new branch, so agents don’t collide.")
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.unixExecutable, .item]) { result in
            if case .success(let url) = result { save(url.path(percentEncoded: false)) }
        }
        .task {
            // The demo has no real Claude Code to point at.
            guard LaunchOptions.current.demo == nil else { return }
            found = UserEnvironment.find("claude", in: await UserEnvironment.shared.values)
        }
    }

    private var location: String {
        let chosen = host.state.settings.claudePath
        if !chosen.isEmpty { return chosen }
        return found ?? "Looks where your terminal does"
    }

    private func save(_ path: String) {
        var settings = host.state.settings
        settings.claudePath = path
        Task {
            await host.attempt(.saveSettings(settings))
            await host.attempt(.refreshServices)
        }
    }
}

private struct GitHubForm: View {
    let host: HostModel
    @State private var reviewSearch: String
    @FocusState private var isEditing: Bool

    init(host: HostModel) {
        self.host = host
        _reviewSearch = State(initialValue: host.state.settings.reviewSearch)
    }

    private func save() {
        guard reviewSearch != host.state.settings.reviewSearch else { return }
        var settings = host.state.settings
        settings.reviewSearch = reviewSearch
        host.run(.saveSettings(settings))
    }

    var body: some View {
        Form {
            Section {
                ServiceStatusRow(host: host, service: .github)
            } footer: {
                Text("Redcar uses the account that the GitHub CLI, gh, is signed in to. It keeps no GitHub password or token of its own.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                TextField("Waiting for my review", text: $reviewSearch, prompt: Text(verbatim: "review-requested:@me"))
                    .autocorrectionDisabled()
                    .onSubmit(save)
                    .focused($isEditing)
                    .onChange(of: isEditing) { if !isEditing { save() } }
            } header: {
                Text("Morning summary")
            } footer: {
                Text("A GitHub search for the pull requests you should review. Change it if your team doesn’t request reviews, for example to “repo:my-org/my-repo review:required -author:@me”.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("In Terminal") {
                command("Install the GitHub CLI", "brew install gh")
                command("Sign in", "gh auth login")
                command("Use another account", "gh auth switch")
            }
        }
        .formStyle(.grouped)
    }

    private func command(_ title: String, _ text: String) -> some View {
        LabeledContent(title) {
            Text(text).monospaced().textSelection(.enabled)
            CopyTextButton(text: text)
        }
    }
}
#endif
