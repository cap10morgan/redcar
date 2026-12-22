import RedcarModel
import SwiftUI

/// Something a person wrote that was on its way when the connection went. Until it is known whether it arrived
/// it is kept aside: it isn't lost, and no press of a button sends it a second time.
struct Unconfirmed: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var draft: AgentDraft
    var sent = Date.now
    /// How often the host had the same already.
    var copies = 0
    /// The host can't tell any more, and it wasn't found there. A person has to decide.
    var needsDecision = false

    static let title = "Not known yet whether this arrived"
    static let hopelessTitle = "Nobody can tell whether this arrived"
}

/// Shows it beside where it was written.
struct UnconfirmedNote: View {
    let unconfirmed: Unconfirmed
    /// What to look at before sending it again.
    let advice: String
    let putBack: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(unconfirmed.needsDecision ? Unconfirmed.hopelessTitle : Unconfirmed.title, systemImage: "questionmark.circle")
                Spacer(minLength: 8)
                CopyButton(text: unconfirmed.draft.message)
            }
            Text(words)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
            if unconfirmed.needsDecision {
                Text(advice).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Put Back", action: putBack)
                    Button("Discard", role: .destructive, action: discard)
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var words: String {
        let count = unconfirmed.draft.images.count
        let parts = [unconfirmed.draft.message, count == 0 ? "" : count == 1 ? "1 image" : "\(count) images"]
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
