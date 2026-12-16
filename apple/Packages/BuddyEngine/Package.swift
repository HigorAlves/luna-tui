// swift-tools-version: 6.2
// BuddyEngine: the twelve buddies, the engine that animates them and their moments.
// SwiftUI/Canvas only; no app state. Depends on LunaDesign for each buddy's theme.
import PackageDescription

let package = Package(
    name: "BuddyEngine",
    platforms: [.macOS(.v26)],
    products: [.library(name: "BuddyEngine", targets: ["BuddyEngine"])],
    dependencies: [.package(path: "../LunaDesign")],
    targets: [
        .target(name: "BuddyEngine", dependencies: [.product(name: "LunaDesign", package: "LunaDesign")]),
        .testTarget(name: "BuddyEngineTests", dependencies: ["BuddyEngine"]),
    ]
)
