import RedcarModel
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.agents(in: .waiting), id: \.agent.id) { Text($0.agent.title) }
    }
}
