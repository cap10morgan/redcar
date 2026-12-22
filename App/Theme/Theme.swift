import RedcarModel
import SwiftUI

extension Color {
    /// The red of the car. Identity and the primary action only.
    static let carRed = Color("CarRed")
    /// The same behind white text, for which the lighter red of the dark mode is too light.
    static let carRedFill = Color("CarRedFill")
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

extension View {
    /// The one thing most people will want to press.
    func primaryButton() -> some View { buttonStyle(.borderedProminent).tint(.carRedFill) }

    /// `.plain`, and on a touch screen large enough for a finger, however small it is drawn.
    func quietButton() -> some View {
        #if os(iOS)
        buttonStyle(FingerSizedButton())
        #else
        buttonStyle(.plain)
        #endif
    }

    /// Lets what is finger sized reach into the empty space around it, so that it sits where its drawing would.
    func reachingOut(_ edges: Edge.Set = .all) -> some View {
        #if os(iOS)
        padding(edges, -11)
        #else
        self
        #endif
    }

    /// As `quietButton`, for the label of a menu.
    func fingerSized() -> some View {
        #if os(iOS)
        frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct FingerSizedButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fingerSized().opacity(configuration.isPressed ? 0.4 : 1)
    }
}
#endif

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
