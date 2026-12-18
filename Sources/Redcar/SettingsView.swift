import SwiftUI

struct SettingsView: View {
    /// Empty means "find `claude` on the PATH".
    @AppStorage("claudeExecutablePath") private var claudeExecutablePath = ""

    var body: some View {
        Form {
            TextField("Claude Code path", text: $claudeExecutablePath, prompt: Text("Find claude automatically"))
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
