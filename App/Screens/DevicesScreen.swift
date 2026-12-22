import SwiftUI

struct DevicesScreen: View {
    @State private var showsSettings = false

    var body: some View {
        DevicesForm()
            .navigationTitle("Devices")
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings", systemImage: "gearshape") { showsSettings = true }
                }
            }
            .sheet(isPresented: $showsSettings) { SettingsScreen() }
            #endif
    }
}
