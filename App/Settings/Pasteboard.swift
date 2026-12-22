import SwiftUI

@MainActor
enum Pasteboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// Copies `text` and says so.
struct CopyTextButton: View {
    let text: String
    @State private var copies = 0
    @State private var justCopied = false

    var body: some View {
        Button(justCopied ? "Copied" : "Copy", systemImage: justCopied ? "checkmark" : "doc.on.doc") {
            Pasteboard.copy(text)
            copies += 1
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Copy")
        .accessibilityLabel(justCopied ? "Copied" : "Copy \(text)")
        .task(id: copies) {
            guard copies > 0 else { return }
            justCopied = true
            try? await Task.sleep(for: .seconds(2))
            justCopied = false
        }
    }
}
