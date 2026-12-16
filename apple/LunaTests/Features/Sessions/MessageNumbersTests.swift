import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Each prompt of yours gets a number (#M1, #M2…) and a time; the thread and the composer point back with it.
struct MessageNumbersTests {
    @Test func promptsAreNumberedInThreadOrder() {
        let a = AgentMessage(role: .user, text: "one")
        let r = AgentMessage(role: .assistant, text: "ok")
        let b = AgentMessage(role: .user, text: "two")
        let q = AgentMessage(role: .user, text: "later", waiting: .queued)
        let n = MessageNumbers.numbers([a, r, b, q])
        #expect(n[a.id] == 1)
        #expect(n[b.id] == 2)
        #expect(n[r.id] == nil, "replies have no number")
        #expect(n[q.id] == nil, "a queued message isn't sent yet")
    }

    @Test func aReferenceParses() {
        #expect(MessageNumbers.reference("#M3") == 3)
        #expect(MessageNumbers.reference("#M12") == 12)
        #expect(MessageNumbers.reference("#M0") == nil)
        #expect(MessageNumbers.reference("#Mx") == nil)
        #expect(MessageNumbers.label(3) == "#M3")
    }

    @Test func aMessageKnowsWhenItWasSent() {
        let before = Date()
        let m = AgentMessage(role: .user, text: "now")
        #expect((m.sentAt ?? .distantPast) >= before)
    }
}

/// A message's time is kept with the session, so a relaunch shows it again.
@MainActor
struct MessageTimeArchiveTests {
    @Test func aRelaunchKeepsWhenEachMessageWasSent() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        var m = AgentMessage(role: .user, text: "one")
        m.sentAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        s.messages = [m]
        let data = try JSONEncoder().encode(SavedSession(s))
        let back = try #require(try JSONDecoder().decode(SavedSession.self, from: data).session)
        #expect(back.messages.first?.sentAt == m.sentAt)
    }
}
