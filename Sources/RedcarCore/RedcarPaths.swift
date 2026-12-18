import Foundation

/// Where Redcar keeps its files on disk.
public enum RedcarPaths {
    /// `~/Library/Application Support/Redcar`
    public static var applicationSupport: URL {
        URL.applicationSupportDirectory.appending(path: "Redcar", directoryHint: .isDirectory)
    }

    /// `~/Library/Application Support/Redcar/plugins`. Plugins dropped here are picked up
    /// while the app is running.
    public static var plugins: URL {
        applicationSupport.appending(path: "plugins", directoryHint: .isDirectory)
    }
}
