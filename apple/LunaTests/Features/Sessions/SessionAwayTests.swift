import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The away summary starts at the first turn that ended while the session wasn't shown.
@MainActor
@Suite(.tags(.process))
struct SessionAwayTests {
    private func settle() async { await Task.yield(); try? await Task.sleep(for: .seconds(AgentSessionStore.streamBeat * 2)) }

    @Test func aTurnEndingUnseenMarksWhereTheAwaySummaryStarts() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        store.viewing = nil
        try await store.send("first", to: id)
        let first = try #require(store.sessions[0].messages.last?.id)
        fake.feed.yield(.message("Done."))
        fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions[0].unseenFrom == first }
        #expect(store.sessions[0].unseenFrom == first)

        try await store.send("second", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(store.sessions[0].unseenFrom == first, "the first unseen turn stays where it starts")

        store.markRead(id)
        #expect(store.sessions[0].unseenFrom == nil)
    }

    @Test func aTurnEndingInViewIsSeen() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        store.viewing = id
        try await store.send("go", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions[0].status == .idle }
        #expect(store.sessions[0].unseenFrom == nil)
    }
}
