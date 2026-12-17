import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// The agent's thinking reaches the session as its own event, from either CLI
/// (Claude Code's `thinking` blocks; Codex's `reasoning` item, 0.171.0's schema, 2026-11-27).
struct ThinkingStreamTests {
    private func stream(_ event: [String: Any]) -> [String: Any] { ["type": "stream_event", "event": event] }

    private var streamedThought: [[String: Any]] {
        [stream(["type": "message_start", "message": ["id": "m1"]]),
         stream(["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]]),
         stream(["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "The held request "]]),
         stream(["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "abc"]]),
         stream(["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "needs its tool id."]]),
         stream(["type": "content_block_stop", "index": 0])]
    }

    private func thoughts(_ events: [AgentEvent]) -> [String] {
        events.compactMap { if case .thinking(let t) = $0 { t } else { nil } }
    }

    @Test func claudeStreamsThinking() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let events = try streamedThought.flatMap { try p.receive($0).events }
        #expect(thoughts(events) == ["The held request needs its tool id."])
    }

    @Test func aWholeMessagesThinkingIsReadToo() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let whole: [String: Any] = ["type": "assistant", "message": ["id": "m2", "content": [
            ["type": "thinking", "thinking": "Check the hook first.", "signature": "x"],
            ["type": "text", "text": "Done."]]]]
        let events = try p.receive(whole).events
        #expect(thoughts(events) == ["Check the hook first."])
        let at = try #require(events.firstIndex(of: .thinking("Check the hook first.")))
        #expect(events[(at + 1)...].contains { if case .textDelta = $0 { true } else { false } }, "the thought comes before the reply")
    }

    @Test func aStreamedThoughtIsNotSaidAgainByTheWholeMessage() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        var events = try streamedThought.flatMap { try p.receive($0).events }
        events += try p.receive(["type": "assistant", "message": ["id": "m1", "content": [
            ["type": "thinking", "thinking": "The held request needs its tool id.", "signature": "x"]]]]).events
        #expect(thoughts(events).count == 1)
    }

    @Test func anEmptyThoughtSaysNothing() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let events = try [stream(["type": "message_start", "message": ["id": "m1"]]),
                          stream(["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]]),
                          stream(["type": "content_block_stop", "index": 0])].flatMap { try p.receive($0).events }
        #expect(thoughts(events).isEmpty)
    }

    @Test func codexReasoningSummary() {
        var s = CodexStream(threadId: "t")
        let item: [String: Any] = ["type": "reasoning", "id": "r1", "summary": ["Check the tests first.", "Then the hook."], "content": []]
        let events = s.receive(.notification(method: "item/completed",
                                             params: JSONValue.wrap(["threadId": "t", "turnId": "u", "item": item]))).events
        #expect(thoughts(events) == ["Check the tests first.\n\nThen the hook."])
    }

    @Test func codexReasoningFallsBackToItsContent() {
        var s = CodexStream(threadId: "t")
        let item: [String: Any] = ["type": "reasoning", "id": "r1", "summary": [], "content": ["Raw reasoning."]]
        let events = s.receive(.notification(method: "item/completed",
                                             params: JSONValue.wrap(["threadId": "t", "turnId": "u", "item": item]))).events
        #expect(thoughts(events) == ["Raw reasoning."])
        var quiet = CodexStream(threadId: "t")
        let empty: [String: Any] = ["type": "reasoning", "id": "r2"]
        #expect(thoughts(quiet.receive(.notification(method: "item/completed",
                                                     params: JSONValue.wrap(["threadId": "t", "item": empty]))).events).isEmpty)
    }
}

/// A thought is kept in the thread before the reply it led to, and with the session.
@MainActor
@Suite(.tags(.process))
struct ThinkingThreadTests {
    @Test func aThoughtLandsBeforeItsReplyAndIsSaved() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("why", to: id)
        fake.feed.yield(.messageStarted(id: "m1"))
        fake.feed.yield(.thinking("Look at the hook."))
        fake.feed.yield(.message("Because."))
        await soon { store.sessions[0].messages.last?.role == .assistant }
        let roles = store.sessions[0].messages.map(\.role)
        #expect(roles.suffix(2) == [.thought, .assistant])
        #expect(store.sessions[0].messages.first { $0.role == .thought }?.text == "Look at the hook.")
        let data = try JSONEncoder().encode(SavedSession(store.sessions[0]))
        let saved = try JSONDecoder().decode(SavedSession.self, from: data)
        #expect(saved.messages.contains { $0.role == "thought" && $0.text == "Look at the hook." })
        let back = try #require(saved.session)
        #expect(back.messages.contains { $0.role == .thought && $0.text == "Look at the hook." })
    }
}
