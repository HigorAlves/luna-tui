// swift-tools-version: 6.2
// LunaNetworking: how Luna talks HTTP. One ephemeral-only transport (no cookies, no disk cache,
// and no way to build another kind), request building, retry rules as values, refresh-on-401,
// paging, WebSocket and server-sent events, a log hook that never sees a body, a fake for tests.
import PackageDescription

let package = Package(
    name: "LunaNetworking",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LunaNetworking", targets: ["LunaNetworking"])],
    dependencies: [.package(path: "../LunaCore")],
    targets: [
        .target(name: "LunaNetworking", dependencies: [.product(name: "LunaCore", package: "LunaCore")]),
        .testTarget(name: "LunaNetworkingTests", dependencies: ["LunaNetworking"]),
    ]
)
