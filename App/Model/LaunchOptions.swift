import Foundation

/// `--demo` shows made-up work instead of this device's own. `--demo-empty` shows a first
/// launch. `--screen agents` opens on a screen; `--agent` opens the demo's review agent.
/// `--data <folder>` keeps everything in that folder, apart from the real thing.
struct LaunchOptions {
    enum Demo { case full, empty }
    var demo: Demo?
    var screen: AppModel.Screen?
    var opensAgent = false
    var dataFolder: URL?
    /// The app is only there to hold its unit tests, so it must not do anything by itself.
    var isTesting = false

    /// Where the app keeps its own files. The demo and the tests leave nothing among the real ones.
    var supportFolder: URL {
        if let dataFolder { return dataFolder }
        if demo != nil || isTesting { return FileManager.default.temporaryDirectory.appending(path: "RedcarDemo", directoryHint: .isDirectory) }
        return URL.applicationSupportDirectory.appending(path: "io.github.cap10morgan.Redcar", directoryHint: .isDirectory)
    }

    /// Trying Redcar out changes none of the real one's choices, such as the Mac chosen last.
    var defaultsName: String? {
        if isTesting { return "io.github.cap10morgan.Redcar.tests" }
        if demo != nil { return "io.github.cap10morgan.Redcar.demo" }
        return dataFolder == nil ? nil : "io.github.cap10morgan.Redcar.data"
    }

    static let current: LaunchOptions = {
        var options = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)
        options.isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        return options
    }()

    init(arguments: [String]) {
        if arguments.contains("--demo") { demo = .full }
        if arguments.contains("--demo-empty") { demo = .empty }
        if let i = arguments.firstIndex(of: "--screen"), arguments.indices.contains(i + 1) { screen = .init(rawValue: arguments[i + 1]) }
        if let i = arguments.firstIndex(of: "--data"), arguments.indices.contains(i + 1) { dataFolder = URL(filePath: arguments[i + 1], directoryHint: .isDirectory) }
        opensAgent = arguments.contains("--agent")
    }
}

extension UserDefaults {
    /// Where every `AppStorage` of Redcar keeps its value.
    @MainActor static let redcar: UserDefaults = {
        let options = LaunchOptions.current
        guard let name = options.defaultsName, let own = UserDefaults(suiteName: name) else { return .standard }
        // The demo looks the same each time.
        if options.demo != nil || options.isTesting { own.removePersistentDomain(forName: name) }
        return own
    }()
}
