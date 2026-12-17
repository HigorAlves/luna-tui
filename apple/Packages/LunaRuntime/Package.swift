// swift-tools-version: 6.2
// LunaRuntime: how Luna talks to the system's processes and sockets (child processes, PTYs, the login shell,
// Unix sockets, a minimal HTTP message). No UI; behaviour that depends on the build lives in the app.
import PackageDescription

let package = Package(
    name: "LunaRuntime",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LunaRuntime", targets: ["LunaRuntime"])],
    dependencies: [.package(path: "../LunaCore")],
    targets: [
        .target(name: "LunaRuntime", dependencies: ["LunaCore"]),
        .testTarget(name: "LunaRuntimeTests", dependencies: ["LunaRuntime"]),
    ]
)
