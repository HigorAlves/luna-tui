import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A side question in the store (Labs: Session tools, pin 21): a hidden,
/// read-only fork at the last finished turn; the running turn never touched.
@MainActor
struct SideQuestionStoreTests {
    private func settle() async { await Task.yield(); try? await Task.sleep(for: .seconds(AgentSessionStore.streamBeat * 2)) }

    @Test func aSideQuestionForksReadOnlyAndLeavesTheTurnAlone() async throws {
        var made: [FakeTransport] = []
        var modes: [String] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, mode in
            let f = FakeTransport(); made.append(f); modes.append(mode); return f
        })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        made[0].feed.yield(.started(sessionId: "s1"))
        try await store.send("Fix the ring", to: id)
        made[0].feed.yield(.message("It was the layer."))
        made[0].feed.yield(.turnEnded(TurnSummary()))
        await settle()
        try await store.send("Now the dots", to: id)
        #expect(store.sessions.first { $0.id == id }?.status == .working)

        let side = try #require(try await store.askAside("does it retry?", from: id))
        let copy = try #require(store.sessions.first { $0.id == side })
        #expect(copy.sideOf == id)
        #expect(copy.mode == "plan" && modes.last == "plan", "read only")
        #expect(copy.kind == .claudeCode, "the same engine")
        let asked = try #require(made.last?.sent.last)
        #expect(asked.hasPrefix("does it retry?"))
        #expect(asked.contains("User: Fix the ring") && !asked.contains("Now the dots"), "at the last finished turn")
        #expect(!made[0].stopped, "the running turn goes on")
        #expect(store.sessions.first { $0.id == id }?.status == .working)
        #expect(AgentSessionStore.listed(store.sessions).map(\.id) == [id], "hidden from the sidebar")
        #expect(store.aside(of: id)?.id == side)

        store.discardAside(side)
        #expect(!store.sessions.contains { $0.id == side })
        #expect(!store.previous.contains { $0.id == side }, "deleted, not kept in Previous")
        #expect(store.aside(of: id) == nil)
    }

    @Test func aSecondSideQuestionReplacesTheFirst() async throws {
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() })
        let id = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("Hi", to: id)
        let first = try #require(try await store.askAside("one?", from: id))
        let second = try #require(try await store.askAside("two?", from: id))
        #expect(first != second)
        #expect(!store.sessions.contains { $0.id == first })
        #expect(store.sessions.first { $0.id == second }?.mode == "read-only")
    }
}
