import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// One quiet line where the session changed course.
struct ThreadMarkerTests {
    @Test func eachMarkerSaysWhatHappened() {
        #expect(ThreadMarker.stopped.words == "You stopped the turn")
        #expect(ThreadMarker.model("Sonnet 5.5").words == "Model changed to Sonnet 5.5")
        #expect(ThreadMarker.mode("Accept edits").words == "Mode changed to Accept edits")
        #expect(ThreadMarker.compacted(before: 380_000, after: 41_000).words == "Compacted: 380K → 41K")
        #expect(ThreadMarker.refused("No secrets in prompts").words == "A hook refused the prompt: No secrets in prompts")
    }

    /// A compaction is marked as it happens; what it came to is known only from the next count.
    @Test func aCompactionSaysWhatItKnows() {
        #expect(ThreadMarker.compacted(before: 380_000, after: nil).words == "Compacted from 380K")
        #expect(ThreadMarker.compacted(before: nil, after: nil).words == "Compacted")
        #expect(ThreadMarker.compacted(before: 900, after: 400).words == "Compacted: 900 → 400")
    }

    @Test func eachKnowsItsKind() {
        #expect(ThreadMarker.stopped.kind == .stopped)
        #expect(ThreadMarker.model("x").kind == .model)
        #expect(ThreadMarker.compacted(before: 1, after: 1).kind == .compacted)
        #expect(ThreadMarker.Kind(rawValue: "refused") == .refused)
    }
}

/// The store marks a stop, a model or mode change, a compaction and a refused prompt.
@MainActor
@Suite(.tags(.process))
struct ThreadMarkerStoreTests {
    private func make() async throws -> (AgentSessionStore, FakeTransport, UUID) {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        return (store, fake, id)
    }

    private func markers(_ store: AgentSessionStore) -> [String] {
        store.sessions[0].messages.filter { $0.role == .marker }.map(\.text)
    }

    @Test func aStopIsMarkedOnlyWhileATurnRuns() async throws {
        let (store, _, id) = try await make()
        await soon { store.sessions[0].agentSessionId == "abc" }
        await store.interrupt(id)
        #expect(markers(store).isEmpty, "nothing to stop")
        try await store.send("go", to: id)
        await store.interrupt(id)
        #expect(markers(store) == ["You stopped the turn"])
        #expect(store.sessions[0].messages.last?.markerKind == .stopped)
    }

    @Test func modelAndModeChangesAreMarked() async throws {
        let (store, _, id) = try await make()
        try await store.setMode("acceptEdits", for: id)
        try await store.setMode("acceptEdits", for: id)
        try await store.setModel("model-nobody-lists", for: id)
        #expect(markers(store) == ["Mode changed to Accept edits", "Model changed to model-nobody-lists"], "the same choice again says nothing")
    }

    @Test func aCompactionIsMarkedThenFilledByTheNextCount() async throws {
        let (store, fake, _) = try await make()
        fake.feed.yield(.usage(usedTokens: 380_000, contextWindow: 1_000_000))
        fake.feed.yield(.compacting)
        fake.feed.yield(.compacted)
        await soon { markers(store) == ["Compacted from 380K"] }
        #expect(markers(store) == ["Compacted from 380K"])
        fake.feed.yield(.usage(usedTokens: 41_000, contextWindow: nil))
        fake.feed.yield(.usage(usedTokens: 45_000, contextWindow: nil))
        await soon { markers(store) == ["Compacted: 380K → 41K"] }
        #expect(markers(store) == ["Compacted: 380K → 41K"])
    }

    @Test func aRefusedPromptIsMarked() async throws {
        let (store, fake, _) = try await make()
        fake.feed.yield(.promptRefused("No secrets in prompts"))
        await soon { markers(store) == ["A hook refused the prompt: No secrets in prompts"] }
        #expect(markers(store) == ["A hook refused the prompt: No secrets in prompts"])
    }

    @Test func aMarkerIsSavedWithItsKind() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        s.messages = [AgentMessage(marker: .mode("Plan mode"))]
        let data = try JSONEncoder().encode(SavedSession(s))
        let saved = try JSONDecoder().decode(SavedSession.self, from: data)
        #expect(saved.messages.first?.role == "marker" && saved.messages.first?.toolKind == "mode")
        let back = try #require(saved.session).messages.first
        #expect(back?.role == .marker && back?.markerKind == .mode && back?.text == "Mode changed to Plan mode")
        #expect(back?.tool == nil)
    }
}

/// Claude Code says a hook refused the prompt (verified on 2.1.330, 2026-11-27).
struct PromptRefusedWireTests {
    @Test func claudeSaysAHookRefusedThePrompt() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let frame: [String: Any] = ["type": "system", "subtype": "informational",
                                    "content": "UserPromptSubmit operation blocked by hook:\nNo secrets in prompts\n\nOriginal prompt: hello",
                                    "level": "warning", "prevent_continuation": true,
                                    "prompt_submit_outcome": ["kind": "blocked_by_hook", "prompt_kept": false, "reason": "No secrets in prompts"]]
        #expect(try p.receive(frame).events == [.promptRefused("No secrets in prompts")])
        let other: [String: Any] = ["type": "system", "subtype": "informational", "content": "Something else", "level": "info"]
        #expect(try p.receive(other).events.isEmpty)
    }
}
