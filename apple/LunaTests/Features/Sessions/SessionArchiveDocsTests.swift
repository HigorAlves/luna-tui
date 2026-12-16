import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A session closed and opened again keeps its docs: the text each doc's
/// write carried is saved with it, so the inspector's Docs lists the same
/// docs and versions; a session saved before that lists its docs from the
/// rows it kept and reads the newest from disk.
@MainActor
struct SessionArchiveDocsTests {
    private let root = URL(fileURLWithPath: "/w/luna-notch")
    private func tool(_ id: String, _ name: String, _ input: [String: Any]) -> AgentMessage {
        AgentMessage(role: .tool, text: "", tool: ClaudeStream.record(id: id, tool: name, input: input))
    }

    private func roundTrip(_ s: AgentSession) throws -> AgentSession {
        let data = try JSONEncoder().encode(SavedSession(s))
        return try #require(try JSONDecoder().decode(SavedSession.self, from: data).session)
    }

    @Test func aRelaunchedSessionKeepsItsDocsAndTheirVersions() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: root)
        s.messages = [
            AgentMessage(role: .user, text: "Write the notes"),
            tool("w", "Write", ["file_path": "/w/luna-notch/docs/BRANCH-session-docs.md", "content": "# Branch\n\nOne.\n"]),
            AgentMessage(role: .user, text: "Again"),
            tool("e", "Edit", ["file_path": "/w/luna-notch/docs/BRANCH-session-docs.md", "old_string": "One.", "new_string": "Two."]),
            tool("c", "Write", ["file_path": "/w/luna-notch/App.swift", "content": "let x = 1"]),
            tool("p", "ExitPlanMode", ["plan": "# Plan\n\n1. a\n"]),
            tool("t", "TodoWrite", ["todos": [["content": "A", "status": "completed"]]]),
        ]
        let before = SessionDocs.collect(s.messages, root: root, pendingPlan: nil)
        let after = SessionDocs.collect(try roundTrip(s).messages, root: root, pendingPlan: nil)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.kind) == before.map(\.kind))
        #expect(after.first { $0.kind == .notes }?.versions.map(\.text) == ["# Branch\n\nOne.\n", "# Branch\n\nTwo.\n"])
        #expect(after.first { $0.kind == .notes }?.latest?.added == before.first { $0.kind == .notes }?.latest?.added, "its counts too")
    }

    /// Shell and Changes come back as they were: each row keeps its kind, a
    /// command its output and exit, an edit what it changed.
    @Test func aRelaunchedSessionKeepsItsShellAndChanges() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: root)
        var failed = ClaudeStream.record(id: "b2", tool: "Bash", input: ["command": "xcodebuild test"])
        failed.output = "Exit code 65\n** TEST FAILED **"; failed.isError = true; failed.exitCode = 65; failed.finished = true
        failed.startedAt = Date(timeIntervalSince1970: 100); failed.endedAt = Date(timeIntervalSince1970: 172)
        var ok = ClaudeStream.record(id: "b1", tool: "Bash", input: ["command": "git status"])
        ok.output = "clean"; ok.finished = true
        s.messages = [
            AgentMessage(role: .user, text: "go"),
            AgentMessage(role: .tool, text: "", tool: ok),
            tool("e", "Edit", ["file_path": "/w/luna-notch/App.swift", "old_string": "let x = 1", "new_string": "let x = 2\nlet y = 3"]),
            tool("r", "Read", ["file_path": "/w/luna-notch/README.md"]),
            AgentMessage(role: .tool, text: "", tool: failed),
        ]
        let back = try roundTrip(s)
        let tools = { (m: [AgentMessage]) in m.compactMap(\.tool) }
        #expect(tools(back.messages).map(\.kind) == tools(s.messages).map(\.kind))
        let shell = ShellLog.rows(from: tools(back.messages))
        #expect(shell.count == 2)
        #expect(shell.map(\.ok) == ShellLog.rows(from: tools(s.messages)).map(\.ok))
        #expect(tools(back.messages).last?.exitCode == 65)
        #expect(tools(back.messages).last?.duration == 72)
        let before = ChangeTree.folders(tools(s.messages), root: root).flatMap(\.files)
        let after = ChangeTree.folders(tools(back.messages), root: root).flatMap(\.files)
        #expect(after.map(\.path) == before.map(\.path))
        #expect(after.map(\.added) == before.map(\.added) && after.map(\.removed) == before.map(\.removed))
    }

    /// Rows saved before kinds were kept get theirs back from their labels.
    @Test func anOldSessionsRowsGetTheirKindsBack() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"claudeCode","cwd":"/w/luna-notch","title":"t","mode":"default","lastActivity":0,"messages":[{"role":"user","text":"go"},{"role":"tool","text":"Run · git status","toolLabel":"Run · git status","toolDetail":"git status","toolOutput":"clean"},{"role":"tool","text":"Read · README.md","toolLabel":"Read · README.md","toolDetail":"/w/luna-notch/README.md"},{"role":"tool","text":"Grep · foo","toolLabel":"Grep · foo","toolDetail":"foo"}]}"#
        let s = try #require(try JSONDecoder().decode(SavedSession.self, from: Data(old.utf8)).session)
        #expect(s.messages.compactMap(\.tool).map(\.kind) == [.command, .read, .other])
        #expect(ShellLog.rows(from: s.messages.compactMap(\.tool)).count == 1)
    }

    /// Sessions saved before the writes were kept: their docs come back from the rows, read from disk when shown.
    @Test func aSessionSavedBeforeListsItsDocsFromTheRows() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"claudeCode","cwd":"/w/luna-notch","title":"t","mode":"default","lastActivity":0,"messages":[{"role":"user","text":"go"},{"role":"tool","text":"Write · BRANCH-session-docs.md","toolLabel":"Write · BRANCH-session-docs.md","toolDetail":"/w/luna-notch/docs/BRANCH-session-docs.md"},{"role":"tool","text":"Write · App.swift","toolLabel":"Write · App.swift","toolDetail":"/w/luna-notch/App.swift"}]}"#
        let s = try #require(try JSONDecoder().decode(SavedSession.self, from: Data(old.utf8)).session)
        let docs = SessionDocs.collect(s.messages, root: root, pendingPlan: nil)
        #expect(docs.map(\.name) == ["BRANCH-session-docs.md"])
        #expect(docs.first?.versions.count == 1 && docs.first?.latest?.text == nil, "its text is read from disk when shown")
    }

    @Test func aHugeDocKeepsItsPlaceNotItsText() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: root)
        let big = String(repeating: "a", count: SavedSession.docLimit + 1)
        s.messages = [AgentMessage(role: .user, text: "go"), tool("w", "Write", ["file_path": "/w/luna-notch/big.md", "content": big])]
        let docs = SessionDocs.collect(try roundTrip(s).messages, root: root, pendingPlan: nil)
        #expect(docs.map(\.name) == ["big.md"])
        #expect(docs.first?.latest?.text == nil, "past the limit it is read from disk")
    }
}
