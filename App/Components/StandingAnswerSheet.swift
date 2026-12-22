import RedcarModel
import SwiftUI

struct StandingAnswerSheet: View {
    /// Turns the answer the user is about to give into a trigger that always gives it.
    let host: HostModel
    let agent: Agent
    let answer: String

    var body: some View { Text("StandingAnswerSheet") }
}
