import Foundation

/// The app's own Swift sources, for the scans that pin who may call what:
/// `Luna/**/*.swift` under the Xcode project's root, with their code. A
/// comment is not code, so lines that are only a comment are left out of
/// what a scan matches.
enum LunaSources {

    struct File {
        /// The file's name, "WindowReader.swift".
        let name: String
        let path: String
        /// The file's lines, comment-only lines left out.
        let code: [String]

        func contains(_ needle: String) -> Bool { code.contains { $0.contains(needle) } }
    }

    /// apple/, the Xcode project's root: LunaTests/Support/LunaSources.swift → apple/.
    /// Every test that reads a source file by path starts here, so a test file can move
    /// within LunaTests without its path arithmetic changing.
    static var appRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// apple/LunaTests, where the test fixtures are kept.
    static var testsRoot: URL { appRoot.appendingPathComponent("LunaTests") }

    /// apple/Luna.
    static var root: URL { appRoot.appendingPathComponent("Luna") }

    /// Every Swift file under apple/Luna whose path holds `marker`, sorted: "/Island/" is the
    /// notch's views of every feature, "/Window/" the Luna window's.
    static func urls(containing marker: String) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return walk.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.path.contains(marker) }
            .sorted { $0.path < $1.path }
    }

    /// The island controller's code: the controller and the four collaborators it fronts
    /// (the buddy's drag, its petting, the monitors, the snapping, focus and drop wiring), one text, so a
    /// scan reads every file the controller's behaviour now lives in.
    static func islandWindowSource() throws -> String {
        try ["IslandWindowController", "BuddyDrag", "BuddyPetting", "IslandMonitors", "IslandSnapWiring", "IslandFocusWiring", "IslandDropZone"]
            .map { try String(contentsOfFile: path("\($0).swift"), encoding: .utf8) }
            .joined(separator: "\n")
    }

    /// The notch's views: Shells/Island and every feature's Island folder, plus LocalKeys
    /// (the island's key modifier, which moved to App/ but was scanned as an island view).
    static var islandViews: [URL] { urls(containing: "/Island/") + urls(containing: "/App/LocalKeys.swift") }

    /// The Luna window's views: Shells/Window and every feature's Window folder (the Luna
    /// machine's own views, never scanned, are left out).
    static var windowViews: [URL] { urls(containing: "/Window/").filter { !$0.path.contains("/Machine/") } }

    /// The one source file named `file` (its name is unique under apple/Luna), as a path.
    static func path(_ file: String) -> String {
        let found = urls(containing: "/\(file)")
        return found.count == 1 ? found[0].path : "missing-or-ambiguous/\(file)"
    }

    /// Read once for the whole test run: about 780 files, and 28 call sites.
    static func all() throws -> [File] { try cached.get() }

    private static let cached = Result { try readAll() }

    private static func readAll() throws -> [File] {
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return try walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { url in
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            return File(name: url.lastPathComponent, path: url.path, code: code)
        }
    }

    static func files(containing needle: String) throws -> [File] {
        try all().filter { $0.contains(needle) }
    }

    /// The name of the function each line holding `needle` sits in: the
    /// nearest `func` above it, with any `Timer` met on the way between.
    static func enclosing(_ needle: String, in file: File) -> [(function: String, timer: Bool)] {
        file.code.indices.filter { file.code[$0].contains(needle) }.map { at in
            var timer = false
            for line in file.code[...at].reversed() {
                if line.contains("Timer") { timer = true }
                if let range = line.range(of: "func ") {
                    let name = line[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                    return (String(name), timer)
                }
            }
            return ("", timer)
        }
    }
}
