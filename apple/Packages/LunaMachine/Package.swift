// swift-tools-version: 6.2
// LunaMachine: Luna's client for the Luna machine (luna-tui's HTTP API on 127.0.0.1:4318).
// The machine works; Luna draws. Depends on LunaNetworking for HTTP; no AppKit: wire types, one client, one event stream.
import PackageDescription

let package = Package(
    name: "LunaMachine",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LunaMachine", targets: ["LunaMachine"])],
    dependencies: [.package(path: "../LunaNetworking")],
    targets: [
        .target(name: "LunaMachine", dependencies: [.product(name: "LunaNetworking", package: "LunaNetworking")]),
        .testTarget(name: "LunaMachineTests", dependencies: ["LunaMachine"], resources: [.copy("Fixtures")]),
    ]
)
