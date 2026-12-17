// swift-tools-version: 6.2
// LunaDesign: Luna's design system. Tokens (colour, theme, motion), the notch's components,
// the window's chrome, content views (Markdown, Mermaid) and Core Animation loops.
// SwiftUI + AppKit, no app types.
import PackageDescription

let package = Package(
    name: "LunaDesign",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LunaDesign", targets: ["LunaDesign"])],
    dependencies: [.package(path: "../LunaCore")],
    targets: [
        .target(name: "LunaDesign", dependencies: [.product(name: "LunaCore", package: "LunaCore")]),
        .testTarget(name: "LunaDesignTests", dependencies: ["LunaDesign"]),
    ]
)
