import SwiftUI

struct SettingsScreen: View {
    var body: some View {
        #if os(macOS)
        MacSettings()
        #else
        MobileSettings()
        #endif
    }
}
