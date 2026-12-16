import Testing
import Foundation

/// The singletons' ratchet. `Type.shared` is how a file reaches a long-lived object without being
/// handed it; `Composition` is the one place that may. Every other file may keep only as many as
/// its folder's allowance (`LunaTests/Support/Singletons/<Name>.allow`, one "path<TAB>count" a
/// line) says, and the numbers only go down: a file that reads fewer than it is allowed must
/// lower its line, so the allowance stays true. A `Logic/` folder is pure and allows none.
struct SingletonRatchetTests {
    /// Apple's own `.shared`, not Luna's.
    static let system: Set<String> = [
        "NSWorkspace", "NSApplication", "URLSession", "FileManager", "NSPasteboard", "UserDefaults", "NotificationCenter",
        "NSCursor", "NSFontManager", "NSSpellChecker", "ProcessInfo", "NSScreen", "DistributedNotificationCenter",
        "NSRunningApplication", "NSColorPanel", "NSDocumentController", "NSHelpManager", "UNUserNotificationCenter",
        "NSAppleEventManager", "AVAudioApplication", "NSFontPanel", "NSColorSampler", "NSSharingServicePicker",
        "SMAppService", "SCContentSharingPicker", "CKContainer", "NSHapticFeedbackManager", "NSDraggingSession"
    ]

    static let pattern = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9]+\.shared\b"#)

    /// Path (relative to apple/Luna) → count, for every Swift file with at least one.
    static func counts() throws -> [String: Int] {
        let root = LunaSources.root
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [:] }
        var out: [String: Int] = [:]
        for case let url as URL in walk where url.pathExtension == "swift" {
            let relative = String(url.path.dropFirst(root.path.count + 1))
            if relative == "App/Composition.swift" { continue }
            var n = 0
            for raw in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n") {
                var line = raw
                if let c = line.range(of: "//") { line = String(line[..<c.lowerBound]) }
                if line.trimmingCharacters(in: .whitespaces).isEmpty || line.contains("static let shared") || line.contains("static var shared") { continue }
                let ns = line as NSString
                for m in pattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let name = ns.substring(with: m.range).replacingOccurrences(of: ".shared", with: "")
                    if !system.contains(name) { n += 1 }
                }
            }
            if n > 0 { out[relative] = n }
        }
        return out
    }

    /// The allowance file a path belongs to: App, Shells-Island, Features-Board, Features-Integrations-Slack …
    static func allowName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        switch parts[0] {
        case "App": return "App"
        case "Shells": return "Shells-\(parts[1])"
        case "Features":
            if parts[1] == "Integrations", parts.count > 3 { return "Features-Integrations-\(parts[2])" }
            return "Features-\(parts[1])"
        default: return parts[0]
        }
    }

    static var allowDirectory: URL { LunaSources.testsRoot.appendingPathComponent("Support/Singletons") }

    static func allowances() throws -> [String: (count: Int, file: String)] {
        var out: [String: (Int, String)] = [:]
        let names = try FileManager.default.contentsOfDirectory(atPath: allowDirectory.path).filter { $0.hasSuffix(".allow") }
        for name in names {
            let text = try String(contentsOf: allowDirectory.appendingPathComponent(name), encoding: .utf8)
            for line in text.components(separatedBy: "\n") where !line.isEmpty {
                let cells = line.components(separatedBy: "\t")
                if cells.count == 2, let n = Int(cells[1]) { out[cells[0]] = (n, name) }
            }
        }
        return out
    }

    @Test func aLogicFolderHasNoSingleton() throws {
        let offenders = try Self.counts().filter { $0.key.contains("/Logic/") }
        #expect(offenders.isEmpty, "Logic is pure: take the collaborator in init, or read it in the Live caller: \(offenders.keys.sorted())")
    }

    @Test func noFileReadsMoreSingletonsThanItsAllowance() throws {
        let allowed = try Self.allowances()
        let over = try Self.counts().filter { $0.value > (allowed[$0.key]?.count ?? 0) }
        #expect(over.isEmpty, "more `Type.shared` than allowed: \(over.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value) > \(allowed[$0.key]?.count ?? 0)" })")
    }

    @Test func theAllowancesOnlyGoDownAndStayTrue() throws {
        let counts = try Self.counts()
        let allowed = try Self.allowances()
        let stale = allowed.filter { (counts[$0.key] ?? 0) < $0.value.count }
        #expect(stale.isEmpty, "lower these lines to the new count (or delete at 0): \(stale.keys.sorted().map { "\($0) now \(counts[$0] ?? 0)" })")
        let gone = allowed.keys.filter { !FileManager.default.fileExists(atPath: LunaSources.root.appendingPathComponent($0).path) }
        #expect(gone.isEmpty, "an allowance names a file that is gone: \(gone.sorted())")
    }

    @Test func eachAllowanceSitsInItsFoldersFile() throws {
        let wrong = try Self.allowances().filter { Self.allowName($0.key) + ".allow" != $0.value.file }
        #expect(wrong.isEmpty, "in the wrong .allow file: \(wrong.keys.sorted())")
    }
}
