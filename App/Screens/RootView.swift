import RedcarModel
import SwiftUI
import UniformTypeIdentifiers

/// The frame around every screen: a sidebar where there is room, tabs where there isn't.
/// Each screen is placed in a `NavigationStack` here and sets only its own title and toolbar.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(DevicesModel.self) private var devices
    @Environment(ShellModel.self) private var shell
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #else
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif
    @State private var chosen: PaletteItem.Action?

    var body: some View {
        @Bindable var model = model
        @Bindable var shell = shell
        frame
            .sheet(isPresented: $model.isStartingAgent) { NewAgentSheet() }
            .sheet(isPresented: $shell.isFinding, onDismiss: runChosen) { CommandPalette { chosen = $0 } }
            .sheet(item: $shell.editing) { TriggerEditor($0) }
            .sheet(item: $shell.removingSeveral) { RemoveAgentsSheet(removal: $0) }
            .modifier(RemoveAgentDialog())
            .modifier(ProblemAlert())
            .onChange(of: devices.incoming) { _, incoming in
                // Someone is standing at the other device waiting for a yes.
                if incoming != nil { model.screen = .devices }
            }
            #if os(macOS)
            .frame(minWidth: 940, minHeight: 480)
            .fileImporter(isPresented: $shell.isAddingProject, allowedContentTypes: [.folder]) { result in
                guard case .success(let folder) = result, let host = model.localHost else { return }
                host.run(.addProject(path: folder.path(percentEncoded: false)))
            }
            .fileDialogConfirmationLabel("Add Project")
            .onAppear {
                shell.showWindow = {
                    openWindow(id: ShellModel.windowID)
                    NSApp.activate()
                }
            }
            #endif
    }

    @ViewBuilder private var frame: some View {
        #if os(macOS)
        SidebarFrame()
        #else
        if widthClass == .compact { TabFrame() } else { SidebarFrame() }
        #endif
    }

    private func runChosen() {
        defer { chosen = nil }
        switch chosen {
        case .open(let ref): model.open(ref.agent, on: ref.host)
        case .show(let screen): model.screen = screen
        case .showTrigger(let ref): model.open(trigger: ref.trigger, on: ref.host)
        case .newAgent: model.isStartingAgent = true
        case .removeFinished: shell.removingSeveral = .finished
        case .addProject: shell.isAddingProject = true
        case .nextWaiting: model.openNextWaiting()
        case .run(let command, let host): host.run(command)
        case nil: break
        }
    }
}

private struct SidebarFrame: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        #if os(iOS)
        if model.screen == .agents, !model.hosts.isEmpty, !model.hasHeardNothing {
            NavigationSplitView {
                sidebar
            } content: {
                AgentsList(opensInPlace: false)
                    .navigationTitle("Agents")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { NewAgentButton() }
                    .connectionBanner()
                    .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
            } detail: {
                NavigationStack { SelectedAgentView().navigationBarTitleDisplayMode(.inline) }
            }
        } else {
            twoColumns
        }
        #else
        twoColumns
        #endif
    }

    private var twoColumns: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack {
                ScreenView(screen: model.screen).toolbar { NewAgentButton() }
            }
            // A pushed page belongs to the screen it came from.
            .id(model.screen)
        }
    }

    private var sidebar: some View {
        List(selection: Binding<AppModel.Screen?> { model.screen } set: { if let screen = $0 { model.screen = screen } }) {
            ForEach([AppModel.Screen.overview, .agents, .triggers, .morning]) { link($0) }
            Section { link(.devices) }
        }
        .navigationTitle("Redcar")
        .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 280)
    }

    private func link(_ screen: AppModel.Screen) -> some View {
        NavigationLink(value: screen) { Label(screen.title, systemImage: screen.symbol) }
            .badge(screen == .agents ? model.waitingCount : 0)
            .accessibilityHint(screen == .agents && model.waitingCount > 0 ? "\(model.waitingCount) waiting for you" : "")
            // Last: a badge hides the link's value from the list, and only the rows of a `ForEach` get it another way.
            .tag(screen)
    }
}

#if os(iOS)
private struct TabFrame: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.screen) {
            ForEach(AppModel.Screen.allCases) { screen in
                Tab(screen.title, systemImage: screen.symbol, value: screen) { stack(screen) }
                    .badge(screen == .agents ? model.waitingCount : 0)
            }
        }
    }

    @ViewBuilder private func stack(_ screen: AppModel.Screen) -> some View {
        if screen == .agents {
            // The selected agent is the pushed page, so opening one from anywhere lands on it.
            NavigationStack(path: Binding { model.selectedAgent.map { [$0] } ?? [] } set: { model.selectedAgent = $0.last }) {
                ScreenView(screen: screen)
                    .toolbar { NewAgentButton() }
                    .navigationDestination(for: AppModel.AgentRef.self) { 
                        // The composer sits at the bottom, where the tabs would be.
                        OpenAgentView(ref: $0).connectionBanner().toolbarVisibility(.hidden, for: .tabBar)
                    }
            }
        } else {
            NavigationStack {
                ScreenView(screen: screen).toolbar { if screen == .overview { NewAgentButton() } }
            }
        }
    }
}
#endif

private struct ScreenView: View {
    @Environment(AppModel.self) private var model
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    private var bannerEdge: VerticalEdge { widthClass == .compact ? .bottom : .top }
    #else
    private let bannerEdge = VerticalEdge.top
    #endif
    let screen: AppModel.Screen

    var body: some View {
        Group {
            if model.hosts.isEmpty, screen != .devices {
                NoMacsView()
            } else if model.hasHeardNothing, screen != .devices {
                NotConnectedView()
            } else {
                switch screen {
                case .overview: OverviewScreen()
                case .agents: AgentsScreen()
                case .triggers: TriggersScreen()
                case .morning: MorningScreen()
                case .devices: DevicesScreen()
                }
            }
        }
        .navigationTitle(screen.title)
        .connectionBanner(edge: bannerEdge)
    }
}

/// An iPhone or iPad before it is paired with anything.
private struct NoMacsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label { Text("Connect to a Mac").fontDesign(.serif) } icon: { Image(systemName: "macbook.and.iphone") }
        } description: {
            Text("Redcar runs on your Mac. Open it there, turn on “Let my other devices connect”, then pair this device.")
        } actions: {
            Button("Find My Mac") { model.screen = .devices }.primaryButton()
        }
    }
}

struct NewAgentButton: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("New Agent", systemImage: "plus") { model.isStartingAgent = true }
                .help("New Agent (⌘N)")
                .disabled(model.hosts.isEmpty)
        }
    }
}

/// Shows the last command that failed, one Mac at a time.
private struct ProblemAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let host = model.hosts.first { $0.problem != nil }
        content.alert(
            host.map { $0.isInDoubt ? HostModel.doubtTitle : model.hostLabel($0).map { "\($0) couldn’t do that" } ?? "That didn’t work" } ?? "",
            isPresented: Binding { host != nil } set: { if !$0 { host?.problem = nil } },
            presenting: host?.problem
        ) { _ in
            Button("OK") { host?.problem = nil }
        } message: {
            Text($0)
        }
    }
}
