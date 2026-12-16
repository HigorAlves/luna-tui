import Testing
import Foundation

/// Every root that hosts SwiftUI puts the app's stores in the environment (`Composition`'s
/// `.lunaEnvironment()`), because a view that reads `@Environment(BoardStore.self)` crashes
/// without it. A new `NSHostingView`, `NSHostingController` or Scene that forgets it fails here.
struct LunaEnvironmentTests {
    /// Root views that apply `.lunaEnvironment()` in their own body, so the hosting view keeps
    /// its type (`IslandWindowTests` finds it as `NSHostingView<IslandRootView>`).
    static let applyItThemselves: [String: String] = ["IslandRootView": "IslandRootView.swift"]

    /// The text of the first argument of the call whose label ends at `start`: up to the
    /// top-level comma or the call's closing parenthesis.
    static func argument(in text: [Character], from start: Int) -> String {
        var depth = 0, i = start, inString = false
        while i < text.count {
            let c = text[i]
            if c == "\"" && (i == 0 || text[i - 1] != "\\") { inString.toggle() }
            else if !inString {
                if "([{".contains(c) { depth += 1 }
                else if ")]}".contains(c) { if depth == 0 { break }; depth -= 1 }
                else if c == "," && depth == 0 { break }
            }
            i += 1
        }
        return String(text[start..<i])
    }

    @Test func everyHostingViewAndControllerAppliesTheEnvironment() throws {
        var checked = 0
        var missing: [String] = []
        for file in try LunaSources.all() {
            let code = Array(file.code.joined(separator: "\n"))
            let text = String(code)
            for label in ["NSHostingView(rootView: ", "NSHostingController(rootView: "] {
                var from = text.startIndex
                while let r = text.range(of: label, range: from..<text.endIndex) {
                    from = r.upperBound
                    checked += 1
                    let at = text.distance(from: text.startIndex, to: r.upperBound)
                    let arg = Self.argument(in: code, from: at)
                    if arg.contains(".lunaEnvironment()") { continue }
                    let name = String(arg.prefix { $0.isLetter || $0.isNumber })
                    if let home = Self.applyItThemselves[name],
                       try String(contentsOfFile: LunaSources.path(home), encoding: .utf8).contains(".lunaEnvironment()") { continue }
                    missing.append("\(file.name): \(label)\(arg.prefix(50))")
                }
            }
        }
        #expect(checked >= 8, "the scan found the roots")
        #expect(missing.isEmpty, "a root without .lunaEnvironment(): \(missing)")
    }

    @Test func everySceneAppliesTheEnvironment() throws {
        let app = try #require(try LunaSources.all().first { $0.name == "LunaApp.swift" })
        let scenes = app.code.filter { line in ["Settings {", "WindowGroup", "Window(", "MenuBarExtra"].contains { line.contains($0) } }
        #expect(!scenes.isEmpty)
        for scene in scenes { #expect(scene.contains(".lunaEnvironment()"), "\(scene)") }
    }

    @Test func theModifierIsComposedInTheCompositionRoot() throws {
        let composition = try #require(try LunaSources.all().first { $0.name == "Composition.swift" })
        #expect(composition.contains("func lunaEnvironment() -> some View"))
    }
}
