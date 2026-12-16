// swift-tools-version: 6.2
// LunaCore: the small shared values every other part of Luna builds on (JSON, the Keychain).
// No dependencies, no UI.
import PackageDescription

let package = Package(
    name: "LunaCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LunaCore", targets: ["LunaCore"])],
    targets: [
        .target(name: "LunaCore"),
        .testTarget(name: "LunaCoreTests", dependencies: ["LunaCore"]),
    ]
)
