import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A session's note is the user's only: kept with the session, never sent to its agent.
@MainActor
@Suite(.tags(.ui))
struct SessionNoteTests {
    @Test func theNoteIsKeptWithTheSession() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        s.note = "check on the 14 inch notch"
        let data = try JSONEncoder().encode(SavedSession(s))
        let back = try #require(try JSONDecoder().decode(SavedSession.self, from: data).session)
        #expect(back.note == "check on the 14 inch notch")
    }

    @Test func aSessionSavedBeforeNotesReadsWithNone() throws {
        let s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(SavedSession(s))) as? [String: Any])
        json["note"] = nil
        let back = try #require(try JSONDecoder().decode(SavedSession.self, from: JSONSerialization.data(withJSONObject: json)).session)
        #expect(back.note == nil)
    }

    @Test func aBlankNoteIsNoNote() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        store.setNote("  \n ", for: id)
        #expect(store.sessions[0].note == nil)
        store.setNote("  mine  ", for: id)
        #expect(store.sessions[0].note == "mine")
    }

    @Test func sendNeverCarriesTheNote() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        store.setNote("PRIVATE-NOTE-WORDS", for: id)
        try await store.send("go on", to: id)
        #expect(!fake.sent.isEmpty)
        #expect(fake.sent.allSatisfy { !$0.contains("PRIVATE-NOTE-WORDS") })
    }

    @Test func theEditorNumbersEachLine() {
        #expect(PromptEditorSheet.lineNumbers("one\ntwo\n\nfour") == "1\n2\n3\n4")
        #expect(PromptEditorSheet.lineNumbers("") == "1")
    }
}
