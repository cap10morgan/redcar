// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RedcarKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "RedcarModel", targets: ["RedcarModel"]),
        .library(name: "RedcarLink", targets: ["RedcarLink"]),
        .library(name: "RedcarEngine", targets: ["RedcarEngine"]),
    ],
    targets: [
        // Value types and the host protocol. Everything else speaks these.
        .target(name: "RedcarModel"),
        // Finding, pairing with and talking to other devices.
        .target(name: "RedcarLink", dependencies: ["RedcarModel"]),
        // Runs triggers and Claude Code. Every file is wrapped in `#if os(macOS)`.
        .target(name: "RedcarEngine", dependencies: ["RedcarModel"]),
        .testTarget(name: "RedcarModelTests", dependencies: ["RedcarModel"]),
        .testTarget(name: "RedcarLinkTests", dependencies: ["RedcarLink"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RedcarEngineTests", dependencies: ["RedcarEngine"], resources: [.copy("Fixtures")]),
    ]
)
