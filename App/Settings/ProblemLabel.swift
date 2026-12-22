import SwiftUI

/// Something that went wrong, in words, next to the thing it is about.
struct ProblemLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }
}
