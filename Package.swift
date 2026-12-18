// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Redcar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Redcar", targets: ["Redcar"]),
        .library(name: "RedcarCore", targets: ["RedcarCore"]),
    ],
    targets: [
        // The SwiftUI app. Views only; anything worth testing belongs in RedcarCore.
        .executableTarget(
            name: "Redcar",
            dependencies: ["RedcarCore"],
            // Plugins installed on first launch, and the Claude Code skill behind
            // "Create new trigger".
            resources: [.copy("BundledPlugins"), .copy("Resources/skills")]
        ),
        // Pure Foundation: plugins, triggers, and running Claude Code. No SwiftUI.
        .target(name: "RedcarCore"),
        .testTarget(name: "RedcarCoreTests", dependencies: ["RedcarCore"]),
    ]
)
