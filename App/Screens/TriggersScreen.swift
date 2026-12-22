import RedcarModel
import SwiftUI

struct TriggersScreen: View {
    var body: some View {
        HostScope { TriggerList(host: $0) }
            .navigationTitle("Triggers")
    }
}

private struct TriggerList: View {
    let host: HostModel
    @Environment(AppModel.self) private var model
    @State private var editing: TriggerEditing?
    @State private var highlighted: Trigger.ID?

    private var triggers: [TriggerStatus] { host.state.triggers }

    var body: some View {
        ScrollViewReader { proxy in form.onChange(of: model.shownTrigger, initial: true) { _, ref in show(ref, proxy) } }
    }

    private func show(_ ref: AppModel.TriggerRef?, _ proxy: ScrollViewProxy) {
        guard let ref, ref.host == host.id else { return }
        model.shownTrigger = nil
        highlighted = ref.trigger
        Task {
            // The rows have to exist before one can be scrolled to.
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation { proxy.scrollTo(ref.trigger, anchor: .center) }
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { highlighted = nil }
        }
    }

    private var form: some View {
        Form {
            Section {
                TriggerComposer(host: host, showsExamples: triggers.count < 8) { draft in
                    editing = TriggerEditing(draft: draft, isNew: true)
                }
            } header: {
                if triggers.isEmpty { introduction }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let trouble = host.trouble(with: .claude) {
                        Text("Claude Code isn’t ready, so describing a trigger won’t work. \(trouble)")
                    }
                    Button("Fill One In Yourself…") {
                        let blank = Trigger(name: "", when: .jira(query: ""), then: .notify(text: ""))
                        editing = TriggerEditing(draft: TriggerDraft(trigger: blank), isNew: true)
                    }
                    #if os(macOS)
                    .buttonStyle(.link)
                    #endif
                    .font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Trigger.Group.allCases) { group in
                let members = triggers.filter { $0.trigger.group == group }
                if !members.isEmpty {
                    Section {
                        ForEach(members) { status in
                            TriggerRow(host: host, status: status) { editing = $0 }
                                .id(status.id)
                                .listRowBackground(highlighted == status.id ? Color.accentColor.opacity(0.15) : nil)
                        }
                    } header: {
                        Text(group.title)
                    } footer: {
                        if let trouble = trouble(with: group), members.contains(where: \.trigger.isOn) {
                            ServiceTrouble(host: host, service: group, text: trouble)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { TriggerEditor($0, host: host) }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What should Redcar watch for?")
                .font(.system(.title, design: .serif))
                .foregroundStyle(Color.primary)
            Text("Say what to look out for and what to do about it, in your own words. Claude writes the trigger, and you check it before it is turned on.")
                .font(.body)
                .fontWeight(.regular)
                .foregroundStyle(Color.secondary)
        }
        .textCase(nil)
        .padding(.vertical, 12)
    }

    private func trouble(with group: Trigger.Group) -> String? {
        switch group {
        case .jira: host.trouble(with: .jira)
        case .github: host.trouble(with: .github)
        case .agents, .schedule, .scripts: nil
        }
    }
}

private struct ServiceTrouble: View {
    let host: HostModel
    let service: Trigger.Group
    let text: String
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = ""
    #endif

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(service.title) can’t be checked. \(text)")
            #if os(macOS)
            if host.isLocal {
                Button("Open Settings") {
                    settingsTab = service == .jira ? "jira" : "github"
                    openSettings()
                }
                .buttonStyle(.link)
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
