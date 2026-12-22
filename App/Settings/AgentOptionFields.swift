import RedcarModel
import SwiftUI

/// Chooses a Claude Code model by alias, by full name, or leaves it to Claude Code.
struct ModelField: View {
    @Binding var model: String?
    @State private var isTyping = false
    @State private var typed = ""

    private static let aliases = ["fable", "opus", "sonnet", "haiku"]
    private static let other = " other"

    var body: some View {
        Picker("Model", selection: choice) {
            Text("Claude Code’s default").tag(String?.none)
            Divider()
            ForEach(Self.aliases, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
            Divider()
            if let model, !Self.aliases.contains(model) { Text(model).tag(String?.some(model)) }
            Text("Other…").tag(String?.some(Self.other))
        }
        .alert("Model name", isPresented: $isTyping) {
            TextField("Full model name", text: $typed)
                .autocorrectionDisabled()
            Button("Use This Model") { if !typed.withoutPadding.isEmpty { model = typed.withoutPadding } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any name that “claude --model” accepts.")
        }
    }

    private var choice: Binding<String?> {
        Binding { model } set: { value in
            if value == Self.other {
                typed = model ?? ""
                isTyping = true
            } else {
                model = value
            }
        }
    }
}

struct EffortField: View {
    @Binding var effort: Effort?

    var body: some View {
        Picker("Effort", selection: $effort) {
            Text("Claude Code’s default").tag(Effort?.none)
            Divider()
            ForEach(Effort.allCases, id: \.self) { Text(Self.title($0)).tag(Effort?.some($0)) }
        }
    }

    static func title(_ effort: Effort) -> String {
        switch effort {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Maximum"
        }
    }
}

struct PermissionModeField: View {
    @Binding var mode: PermissionMode

    var body: some View {
        Picker(selection: $mode) {
            ForEach(PermissionMode.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
        } label: {
            Text("Permissions")
            Text(Self.explanation(mode))
        }
    }

    static func title(_ mode: PermissionMode) -> String {
        switch mode {
        case .manual: "Ask"
        case .acceptEdits: "Accept edits"
        case .auto: "Auto"
        case .plan: "Plan"
        }
    }

    static func explanation(_ mode: PermissionMode) -> String {
        switch mode {
        case .manual: "Asks before edits and commands."
        case .acceptEdits: "Edits files freely and asks before other things."
        case .auto: "Claude Code decides what is safe without asking."
        case .plan: "Reads and plans only. Changes nothing."
        }
    }
}
