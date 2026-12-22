import RedcarModel
import SwiftUI

struct RequestCard: View {
    /// The answerable card for a waiting agent. Used in the agent's detail, on Overview and in the menu bar.
    let host: HostModel
    let agent: Agent

    var body: some View { Text("RequestCard") }
}
