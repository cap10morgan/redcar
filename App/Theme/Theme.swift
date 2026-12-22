import RedcarModel
import SwiftUI

extension Color {
    /// The red of the car. Identity and the primary action only.
    static let carRed = Color("CarRed")
    /// Waiting for you, and nothing else.
    static let brass = Color("Brass")
    /// "Not pushed", as text on an ordinary background, as the bar behind white text, and as a whole page.
    static let unpushed = Color("Unpushed")
    static let unpushedBar = Color("UnpushedBar")
    static let unpushedPage = Color("UnpushedPage")
    /// Finished.
    static let signalGreen = Color("SignalGreen")
    /// Tint behind the morning summary.
    static let cream = Color("Cream")
}

extension Agent.State {
    var title: String {
        switch self {
        case .waiting: "Waiting for you"
        case .working: "Working"
        case .queued: "Queued"
        case .finished: "Finished"
        case .failed: "Failed"
        case .stopped: "Stopped"
        }
    }

    var symbol: String {
        switch self {
        case .waiting: "hand.raised.fill"
        case .working: "circle.dotted"
        case .queued: "clock"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .stopped: "stop.circle"
        }
    }

    var color: Color {
        switch self {
        case .waiting: .brass
        case .working: .primary
        case .queued, .stopped: .secondary
        case .finished: .signalGreen
        // The system's own is too light for text on white.
        case .failed: .red.mix(with: .primary, by: 0.3)
        }
    }
}
