import RedcarModel
import SwiftUI

extension HostModel {
    /// A control's two-way link to one setting. Only for the Mac's own window.
    func setting<Value>(_ key: WritableKeyPath<HostSettings, Value> & Sendable) -> Binding<Value> {
        Binding { self.state.settings[keyPath: key] } set: { value in
            var settings = self.state.settings
            settings[keyPath: key] = value
            self.run(.saveSettings(settings))
        }
    }

    func condition(of service: ServiceStatus.Service) -> ServiceStatus.Condition {
        state.services.first { $0.service == service }?.condition ?? .checking
    }
}
