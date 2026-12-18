import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// Sessions started outside Luna (Labs: Session tools), read only from Claude
/// Code's transcripts and Codex's thread list; Show in Luna resumes one.
@Suite(.tags(.ui)) @MainActor struct OutsideSessionsTests {
    private var projects: URL {
        LunaSources.testsRoot
            .appendingPathComponent("Support/OutsideProjects")
    }
    private var pandacode: URL { projects.appendingPathComponent("-w-pandacode/0a1b2c3d-pandacode.jsonl") }

    @Test func readsAClaudeTranscriptsTitleFolderTurnsAndLastTime() throws {
        let s = try #require(OutsideSessions.claude(at: pandacode))
        #expect(s.id == "0a1b2c3d-pandacode" && s.source == .claudeCode)
        #expect(s.title == "PostToolUse timing", "Claude Code's own name first")
        #expect(s.folder == "/w/pandacode")
        #expect(s.turns == 2, "prompts only: no tool result, command output or subagent")
        #expect(s.lastActivity == OutsideSessions.date("2026-11-09T10:02:09.000Z"))
        #expect(s.messages.map(\.role) == [.prompt, .reply, .prompt, .reply])
        #expect(s.messages[1].text == "The PostToolUse hook fires after the permission dialog closes.", "the reply's words, not its tools or thinking")
        #expect(s.messages[3].anchorIndex == 2 && s.messages[2].number == 2)
    }

    @Test func aTranscriptWithNoNameIsNamedByItsFirstPrompt() throws {
        let s = try #require(OutsideSessions.claude(text: """
        {"type":"user","sessionId":"x","cwd":"/w/a","timestamp":"2026-11-09T10:00:00Z","message":{"role":"user","content":"Port the buddy roster"}}
        """, sessionId: "x"))
        #expect(s.title == "Port the buddy roster" && s.turns == 1)
        #expect(OutsideSessions.claude(text: "", sessionId: "y") == nil, "nothing said, nothing listed")
    }

    @Test func listsEveryTranscriptSkippingLunasOwn() {
        let all = OutsideSessions.claude(projects: projects, skipping: [])
        #expect(Set(all.map(\.id)) == ["0a1b2c3d-pandacode", "9f8e7d6c-lunarun"])
        let theirs = OutsideSessions.claude(projects: projects, skipping: ["9f8e7d6c-lunarun"])
        #expect(theirs.map(\.id) == ["0a1b2c3d-pandacode"])
        #expect(OutsideSessions.claude(projects: projects.appendingPathComponent("nowhere"), skipping: []).isEmpty)
    }

    @Test func readingWritesNothing() throws {
        let before = try Data(contentsOf: pandacode)
        let stamp = try FileManager.default.attributesOfItem(atPath: pandacode.path)[.modificationDate] as? Date
        _ = OutsideSessions.claude(projects: projects, skipping: [])
        #expect(try Data(contentsOf: pandacode) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: pandacode.path)[.modificationDate] as? Date == stamp)
        let source = try #require(LunaSources.urls(containing: "/OutsideSessions.swift").first)
        let code = try String(contentsOf: source, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        for needle in ["forWritingTo", "forUpdating", ".write(to", "createFile", "removeItem", "moveItem", "custom-title"] {
            #expect(!code.contains { $0.contains(needle) }, "\(needle)")
        }
    }

    @Test func codexThreadsFromThreadList() {
        let result: [String: JSONValue] = JSONValue.wrap([
            "data": [
                ["id": "th-1", "preview": "release dry run", "cwd": "/w/luna", "updatedAt": 1_762_500_000, "createdAt": 1_762_400_000,
                 "turns": [["id": "a"], ["id": "b"]]],
                ["id": "th-mine", "preview": "a Luna thread", "cwd": "/w/luna", "updatedAt": 1_762_500_000],
                ["id": "th-2", "preview": "", "cwd": "/w/site", "updatedAt": 1_762_300_000],
            ],
            "nextCursor": NSNull(),
        ])
        let threads = OutsideSessions.codex(threadList: result, skipping: ["th-mine"])
        #expect(threads.map(\.id) == ["th-1", "th-2"])
        #expect(threads[0].title == "release dry run" && threads[0].folder == "/w/luna" && threads[0].source == .codex)
        #expect(threads[0].turns == 2 && threads[1].turns == nil)
        #expect(threads[0].lastActivity == Date(timeIntervalSince1970: 1_762_500_000))
        #expect(threads[1].title == "site", "no preview: the folder's name")
        #expect(threads[0].messages.map(\.text) == ["release dry run"], "the preview is what search reads of it")
    }

    @Test func newestFirstAndTheirWords() {
        let a = OutsideSession(id: "a", source: .claudeCode, title: "a", folder: "/w", turns: 41, lastActivity: Date(timeIntervalSince1970: 10))
        let b = OutsideSession(id: "b", source: .codex, title: "b", folder: "/w", turns: nil, lastActivity: Date(timeIntervalSince1970: 20))
        #expect(OutsideSessions.ordered([a, b]).map(\.id) == ["b", "a"])
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let nov9 = utc.date(from: DateComponents(year: 2026, month: 11, day: 9))!
        let c = OutsideSession(id: "c", source: .claudeCode, title: "c", folder: "/w", turns: 41, lastActivity: nov9)
        #expect(OutsideSessions.line(c, calendar: utc) == "Claude Code · 9 Nov · 41 turns")
        let one = OutsideSession(id: "d", source: .codex, title: "d", folder: "/w", turns: 1, lastActivity: nov9)
        #expect(OutsideSessions.line(one, calendar: utc) == "Codex · 9 Nov · 1 turn")
        #expect(OutsideSessions.showLabel(1) == "Show 1 in Luna" && OutsideSessions.showLabel(0) == "Show in Luna")
        #expect(c.entry.place == .outside && c.entry.id == "outside:c")
    }

    @Test func showInLunaAddsASessionThatResumes() async throws {
        let fake = FakeTransport()
        var resumed: [String?] = []
        let store = AgentSessionStore(makeTransport: { _, _, resume, _, _ in resumed.append(resume); return fake }, archive: nil)
        let outside = try #require(OutsideSessions.claude(at: pandacode))
        let id = store.adopt(outside)
        let s = try #require(store.sessions.first { $0.id == id })
        #expect(s.agentSessionId == "0a1b2c3d-pandacode" && s.kind == .claudeCode && s.status == .idle)
        #expect(s.cwd.path == "/w/pandacode" && s.title == "PostToolUse timing")
        #expect(s.messages.map(\.text).first == "Why does the PostToolUse hook fire late?")
        #expect(store.adopt(outside) == id, "shown once")
        try await store.send("more", to: id)
        #expect(resumed.last == "0a1b2c3d-pandacode", "its next message resumes it")
        store.close(id)
    }

    @Test func neverReadInTheTestHost() async {
        let reader = OutsideSessionsReader()
        await reader.read(skipping: [])
        #expect(reader.sessions.isEmpty && !reader.hasRead, "no transcript, no Codex in the test host")
    }
}
