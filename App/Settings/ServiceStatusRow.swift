import RedcarModel
import SwiftUI

/// Whether a service works, as an icon, a word and what to do about it.
struct ServiceStatusRow: View {
    let host: HostModel
    let service: ServiceStatus.Service
    /// Shows the service's name, for lists of several.
    var showsName = false
    @State private var isChecking = false

    var body: some View {
        LabeledContent {
            Button("Check Again") {
                isChecking = true
                Task {
                    await host.attempt(.refreshServices)
                    isChecking = false
                }
            }
            .disabled(isChecking)
        } label: {
            if showsName { Text(name) }
            Label { Text(words).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(color) }
        }
    }

    private var condition: ServiceStatus.Condition { isChecking ? .checking : host.condition(of: service) }

    private var name: String {
        switch service {
        case .claude: "Claude Code"
        case .github: "GitHub"
        case .jira: "Jira"
        }
    }

    private var words: String {
        switch condition {
        case .checking: "Checking…"
        case .ready(let account): service == .claude ? "Ready, version \(account)" : "Signed in as \(account)"
        case .needsSetup(let text): "Not set up. \(text)"
        case .problem(let text): "Not working. \(text)"
        }
    }

    private var symbol: String {
        switch condition {
        case .checking: "circle.dotted"
        case .ready: "checkmark.circle.fill"
        case .needsSetup: "circle.dashed"
        case .problem: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch condition {
        case .checking, .needsSetup: .secondary
        case .ready: .signalGreen
        case .problem: .red
        }
    }
}
