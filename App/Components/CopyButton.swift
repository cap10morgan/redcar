import SwiftUI

enum Clipboard {
    @MainActor static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// Copies text and says so for a moment.
struct CopyButton: View {
    let text: String
    /// What it copies, where there are several in a row.
    var name: String?
    @State private var hasCopied = false

    var body: some View {
        Button {
            Clipboard.copy(text)
            hasCopied = true
        } label: {
            Label(hasCopied ? "Copied" : "Copy", systemImage: hasCopied ? "checkmark" : "square.on.square")
                .labelStyle(.iconOnly)
                .font(.caption)
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 24, minHeight: 24)
                // Larger than it is drawn, for fingers. Nothing else to press is this close.
                .contentShape(.rect.inset(by: -10))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Copy")
        .accessibilityLabel(hasCopied ? "Copied" : name.map { "Copy \($0)" } ?? "Copy")
        .task(id: hasCopied) {
            guard hasCopied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            hasCopied = false
        }
    }
}
