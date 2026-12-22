import Foundation

/// `--demo` shows made-up work instead of this device's own. `--demo-empty` shows a first
/// launch. `--screen agents` opens on a screen; `--agent` opens the first waiting agent.
struct LaunchOptions {
    enum Demo { case full, empty }
    var demo: Demo?
    var screen: AppModel.Screen?
    var opensAgent = false

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        if arguments.contains("--demo") { demo = .full }
        if arguments.contains("--demo-empty") { demo = .empty }
        if let i = arguments.firstIndex(of: "--screen"), arguments.indices.contains(i + 1) { screen = .init(rawValue: arguments[i + 1]) }
        opensAgent = arguments.contains("--agent")
    }
}
