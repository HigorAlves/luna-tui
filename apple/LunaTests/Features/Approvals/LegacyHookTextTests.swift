import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// Taking luna-hook out of the user's ~/.claude/settings.json as text: their
/// key order, spacing and slashes stay as written, and the diff shown first
/// is the change made. Every file here is a temporary one; never ~/.claude.
struct LegacyHookTextTests {
    /// As a user might have it: keys in their own order, `\/` in one path and not another.
    private let file = #"""
    {
      "model": "opus",
      "permissions": { "allow": ["Bash(git:*)"] },
      "hooks": {
        "Stop": [
          { "hooks": [ { "type": "command", "command": "\"/x/Luna/luna-hook\"" } ] }
        ],
        "PreToolUse": [
          { "hooks": [ { "type": "command", "command": "\"\/x\/Luna\/luna-hook\"" } ] },
          { "matcher": "Bash", "hooks": [ { "type": "command", "command": "\/x\/guard.sh" } ] }
        ],
        "Notification": [
          { "hooks": [ { "type": "command", "command": "/x/notify.sh" } ] },
          { "hooks": [ { "type": "command", "command": "/x/Luna/luna-hook" } ] }
        ]
      },
      "alwaysThinkingEnabled": true
    }
    """#

    private func removal(_ text: String) throws -> HookServer.LegacyHookRemoval {
        try #require(try HookServer.legacyHookRemoval(of: Data(text.utf8)))
    }

    @Test func onlyLunasEntriesAreCutAndTheRestStaysAsWritten() throws {
        let cleaned = String(decoding: try removal(file).cleaned, as: UTF8.self)
        #expect(cleaned == #"""
        {
          "model": "opus",
          "permissions": { "allow": ["Bash(git:*)"] },
          "hooks": {
            "PreToolUse": [
              { "matcher": "Bash", "hooks": [ { "type": "command", "command": "\/x\/guard.sh" } ] }
            ],
            "Notification": [
              { "hooks": [ { "type": "command", "command": "/x/notify.sh" } ] }
            ]
          },
          "alwaysThinkingEnabled": true
        }
        """#)
    }

    @Test func theDiffShownIsTheLinesThatGo() throws {
        let changes = try removal(file).changes
        let removed = changes.filter { $0.mark == .removed }, added = changes.filter { $0.mark == .added }
        #expect(removed.filter { $0.text.contains("luna-hook") }.count == 3)
        #expect(removed.count == 6, "Stop's three lines, two matchers, and the line that loses its comma")
        #expect(added.count == 1 && added[0].text.contains("notify.sh") && !added[0].text.hasSuffix(","),
                "the only line written is one that lost the comma before Luna's entry")
        #expect(changes.contains { $0.text.contains("\"Stop\"") })
        #expect(try removal(file).events == ["Notification", "PreToolUse", "Stop"])
    }

    @Test func removingEveryHookTakesTheHooksKeyWithItsComma() throws {
        let only = "{\n  \"hooks\": {\"Stop\": [{\"hooks\": [{\"command\": \"/x/Luna/luna-hook\"}]}]},\n  \"model\": \"opus\"\n}"
        #expect(String(decoding: try removal(only).cleaned, as: UTF8.self) == "{\n  \"model\": \"opus\"\n}")
        let last = "{\"model\": \"opus\", \"hooks\": {\"Stop\": [{\"hooks\": [{\"command\": \"/x/Luna/luna-hook\"}]}]}}"
        #expect(String(decoding: try removal(last).cleaned, as: UTF8.self) == "{\"model\": \"opus\"}")
        let alone = "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"command\": \"/x/Luna/luna-hook\"}]}]}}"
        #expect(String(decoding: try removal(alone).cleaned, as: UTF8.self) == "{}")
    }

    @Test func nothingOfOursIsNothingToShow() throws {
        #expect(try HookServer.legacyHookRemoval(of: Data(#"{"hooks": {"Stop": [{"hooks": [{"command": "/x/other.sh"}]}]}}"#.utf8)) == nil)
        #expect(try HookServer.legacyHookRemoval(of: Data("not json".utf8)) == nil)
    }

    @Test func theFileIsBackedUpAndWrittenAsShown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("luna"), withIntermediateDirectories: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        try Data(file.utf8).write(to: settingsURL)
        let script = dir.appendingPathComponent("luna/luna-hook")
        try Data("#!/bin/sh".utf8).write(to: script)

        let shown = try #require(try HookServer.legacyHookRemoval(claudeDirectory: dir))
        // Never the default scripts: one of them is the real ~/Library one.
        try HookServer.removeLegacyHooks(claudeDirectory: dir, scripts: [script], shown: shown)

        #expect(try Data(contentsOf: settingsURL) == shown.cleaned)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("settings.json.bak-") }
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(backups[0])) == Data(file.utf8))
        #expect(!FileManager.default.fileExists(atPath: script.path))
    }

    @Test func aFileChangedSinceTheDiffWasShownIsNotWritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        try Data(file.utf8).write(to: settingsURL)
        let shown = try #require(try HookServer.legacyHookRemoval(claudeDirectory: dir))
        let edited = file.replacingOccurrences(of: "opus", with: "sonnet")
        try Data(edited.utf8).write(to: settingsURL)

        #expect(throws: HookServer.LegacyHookError.self) {
            try HookServer.removeLegacyHooks(claudeDirectory: dir, scripts: [], shown: shown)
        }
        #expect(try Data(contentsOf: settingsURL) == Data(edited.utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("settings.json.bak-") }.isEmpty)
    }

    @Test func cutsTakeTheirCommasAndLeaveTheRestReadable() throws {
        let text = Array("[1, 2, 3, 4]".utf8)
        guard case .array(let r, let items) = try JSONSpans.parse(text) else { Issue.record("not an array"); return }
        func cut(_ removed: Set<Int>) -> String {
            String(decoding: JSONSpans.cutting(text, JSONSpans.cuts(container: r, items: items.map(\.range), removed: removed)), as: UTF8.self)
        }
        #expect(cut([0]) == "[2, 3, 4]")
        #expect(cut([1, 2]) == "[1, 4]")
        #expect(cut([2, 3]) == "[1, 2]")
        #expect(cut([0, 3]) == "[2, 3]")
        #expect(cut([0, 1, 2, 3]) == "[]")
        #expect(cut([]) == "[1, 2, 3, 4]")
    }
}
