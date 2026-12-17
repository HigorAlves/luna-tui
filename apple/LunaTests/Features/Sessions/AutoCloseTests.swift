import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Close when it finishes; close empty sessions (Labs: Session tools). Safe
/// because Close means Previous: nothing is deleted, nothing closes while it
/// works or waits on you.
@Suite @MainActor struct AutoCloseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ folder: String = "/w/luna", messages: Int = 1, status: AgentStatus = .idle) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: folder))
        s.status = status
        s.messages = (0..<messages).map { AgentMessage(role: .user, text: "m\($0)") }
        return s
    }

    @Test func anArmedSessionClosesThreeMinutesAfterItsTurnEnds() {
        var s = session()
        s.closesWhenDone = true
        let ended = now
        #expect(!AutoClose.closes(s, endedAt: ended, now: now + 179))
        #expect(AutoClose.closes(s, endedAt: ended, now: now + 180))
        s.closesWhenDone = false
        #expect(!AutoClose.closes(s, endedAt: ended, now: now + 600), "not armed: never")
    }

    @Test func notIfANewTurnStartedOrItWaitsOnYou() {
        var s = session()
        s.closesWhenDone = true
        for busy in [AgentStatus.working, .approval, .question, .starting, .failed("overloaded")] {
            s.status = busy
            #expect(!AutoClose.closes(s, endedAt: now, now: now + 600), "\(busy)")
        }
        s.status = .idle
        s.queue = [UUID()]
        #expect(!AutoClose.closes(s, endedAt: now, now: now + 600), "a message waiting for its turn")
        s.queue = []
        s.turnStartedAt = now + 10
        #expect(!AutoClose.closes(s, endedAt: now, now: now + 600), "a turn started after it ended")
    }

    @Test func emptySessionsInTheFolderClose() {
        let fresh = session(messages: 0)
        let emptyHere = session(messages: 0)
        let talked = session(messages: 2)
        let elsewhere = session("/w/site", messages: 0)
        var busy = session(messages: 0, status: .working)
        busy.title = "busy"
        let gone = AutoClose.empties(in: URL(fileURLWithPath: "/w/luna"), except: fresh.id, among: [fresh, emptyHere, talked, elsewhere, busy])
        #expect(gone == [emptyHere.id])
    }

    @Test func offByDefault() {
        let name = "AutoCloseTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        #expect(!SessionsSettings.closesEmptySessions(in: d))
        d.set(true, forKey: SessionsSettings.closeEmptyKey)
        #expect(SessionsSettings.closesEmptySessions(in: d))
        #expect(!SessionsSettings.closesEmptySessions(in: nil), "the test host reads nothing")
    }

    // MARK: - In the store

    private func settle() async { await Task.yield(); try? await Task.sleep(for: .milliseconds(150)) }

    @Test func theStoreClosesAnArmedSessionToPrevious() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, archive: nil, keepsClosed: { true },
                                      autoCloseDelay: .milliseconds(50))
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        store.closeWhenDone(id, true)
        try await store.send("go", to: id)
        fake.feed.yield(.message("done"))
        fake.feed.yield(.turnEnded(TurnSummary()))
        // Wait for the close itself, not a fixed time: under a full parallel run the 50 ms delay can land late.
        for _ in 0..<60 where !store.sessions.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(store.sessions.isEmpty)
        #expect(store.previous.map(\.id) == [id], "closed to Previous, never deleted")
    }

    @Test func withTheFlagOffNothingClosesByItself() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, archive: nil, keepsClosed: { false },
                                      autoCloseDelay: .milliseconds(50))
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        store.closeWhenDone(id, true)
        try await store.send("go", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(store.sessions.map(\.id) == [id])
    }

    @Test func aNewSessionClosesTheFoldersEmptyOnesWhenAsked() async throws {
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, archive: nil, keepsClosed: { true },
                                      closesEmpty: { true })
        let first = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        let second = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        #expect(store.sessions.map(\.id) == [second])
        #expect(store.previous.map(\.id) == [first])
        let off = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, archive: nil, keepsClosed: { true })
        _ = try await off.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        _ = try await off.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        #expect(off.sessions.count == 2, "off by default")
    }
}
