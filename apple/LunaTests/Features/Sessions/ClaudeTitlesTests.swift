import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Claude Code's transcript, found by the session's id under its projects
/// folder: its names read from the end, a name appended as `/rename` does.
struct ClaudeTitlesTests {
    @Test func aTranscriptIsFoundReadAndAppendedTo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("titles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("-Users-me-project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("abc.jsonl")
        try "{\"type\":\"ai-title\",\"aiTitle\":\"Auto\",\"sessionId\":\"abc\"}\n".write(to: file, atomically: true, encoding: .utf8)
        let titles = ClaudeTitles(projects: root)
        #expect(titles.transcript(sessionId: "abc")?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
        #expect(titles.transcript(sessionId: "nope") == nil)
        #expect(titles.names(sessionId: "abc") == SessionName.Names(ai: "Auto", custom: nil))
        #expect(titles.write("Mine", sessionId: "abc"))
        #expect(titles.names(sessionId: "abc") == SessionName.Names(ai: "Auto", custom: "Mine"))
        #expect(!titles.write("Mine", sessionId: "nope"), "no transcript: nothing is created")
        #expect(titles.transcript(sessionId: "../x") == nil, "an id is a name, never a path")
    }
}
