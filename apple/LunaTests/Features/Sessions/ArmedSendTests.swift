import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Continue after a limit (Labs: Session tools, GxAutomation pin 42): your
/// click arms one send of "Continue where you stopped" at the limit's reset
/// plus a minute; a one-shot timer, kept with the session and armed again at
/// launch; any message of yours or Cancel takes it away; missed by an hour
/// or more (the Mac asleep), it is skipped and said, never sent late.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct ArmedSendTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func continueIsArmedAMinuteAfterTheReset() {
        let reset = now.addingTimeInterval(3600)
        let armed = ArmedSend.continueAfterLimit(until: reset, now: now)
        #expect(armed.text == "Continue where you stopped")
        #expect(armed.at == reset.addingTimeInterval(60))
        #expect(ArmedSend.line(armed).hasPrefix("Armed: sends “Continue where you stopped” at "))
    }

    @Test func itFiresOnTimeOrWithinTheHourAndIsSkippedPastIt() {
        let armed = ArmedSend(text: "x", at: now)
        #expect(ArmedSend.decide(armed, now: now.addingTimeInterval(-30)) == .wait(30))
        #expect(ArmedSend.decide(armed, now: now) == .fire)
        #expect(ArmedSend.decide(armed, now: now.addingTimeInterval(59 * 60)) == .fire, "woke within the hour: sent now")
        #expect(ArmedSend.decide(armed, now: now.addingTimeInterval(3600)) == .skip, "an hour late: skipped and said")
        #expect(ArmedSend.skipped(armed).contains("skipped"))
    }

    @Test func itIsKeptWithTheSession() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/a"))
        s.armed = ArmedSend(text: "Continue where you stopped", at: now)
        let data = try JSONEncoder().encode(SavedSession(s))
        let back = try JSONDecoder().decode(SavedSession.self, from: data)
        #expect(back.armed == s.armed)
    }

    /// The store's clock and its waits, both in the test's hands.
    private final class Clock { var now: Date; init(_ now: Date) { self.now = now } }

    @Test func armedItSendsAtItsTimeAndYourMessageCancelsIt() async throws {
        let fake = FakeTransport()
        let clock = Clock(now), sleeper = ManualSleeper()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, armedSends: true,
                                      armedNow: { clock.now }, armedSleep: { await sleeper.sleep($0) })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/armed"))
        store.arm(ArmedSend(text: "Continue where you stopped", at: now.addingTimeInterval(0.2)), for: id)
        #expect(store.sessions.first?.armed != nil)
        await sleeper.untilWaiting(1)
        #expect(fake.sent.isEmpty, "not before its time")
        clock.now = now.addingTimeInterval(0.2)
        sleeper.fire()
        await soon { fake.sent.contains { $0.contains("Continue where you stopped") } }
        #expect(fake.sent.contains { $0.contains("Continue where you stopped") })
        #expect(store.sessions.first?.armed == nil, "one send, then gone")

        fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions.first?.status == .idle }
        store.arm(ArmedSend(text: "Later", at: now.addingTimeInterval(0.5)), for: id)
        await sleeper.untilWaiting(1)
        try await store.send("I'm back", to: id)
        #expect(store.sessions.first?.armed == nil, "any message of yours takes it away")
        // Its time comes, and nothing is sent: the wait was cancelled, not just late.
        clock.now = now.addingTimeInterval(0.5)
        sleeper.fire()
        for _ in 0..<50 { await Task.yield() }
        #expect(!fake.sent.contains { $0.contains("Later") })

        store.arm(ArmedSend(text: "Never", at: now.addingTimeInterval(0.7)), for: id)
        await sleeper.untilWaiting(1)
        store.disarm(id)
        clock.now = now.addingTimeInterval(0.7)
        sleeper.fire()
        for _ in 0..<50 { await Task.yield() }
        #expect(!fake.sent.contains { $0.contains("Never") })
    }

    @Test func oneMissedByAnHourIsSkippedAndSaid() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, armedSends: true)
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/late"))
        store.arm(ArmedSend(text: "Too late", at: Date().addingTimeInterval(-2 * 3600)), for: id)
        await soon { store.sessions.first?.armed == nil }
        #expect(fake.sent.isEmpty)
        #expect(store.sessions.first?.messages.last?.markerKind == .note)
    }

    // MARK: - Send at, send when (pin 43)

    @Test func theSendButtonsMenuOffersTimesAndSessionsAtWork() {
        let other = UUID()
        let rows = ArmedSend.laterRows(now: now, finishing: [(other, "Usage pane charts")])
        #expect(rows.first?.title == "In 30 minutes")
        #expect(rows.contains { $0.title == "In 1 hour" })
        #expect(rows.contains { $0.title.hasPrefix("Tomorrow at ") })
        #expect(rows.contains { $0.title == "Send when “Usage pane charts” finishes" })
        let in30 = ArmedSend.later(rows[0].id, text: "Run it again", now: now)
        #expect(in30?.at == now.addingTimeInterval(30 * 60))
        let when = ArmedSend.later("after:\(other.uuidString)", text: "Now the docs", now: now, finishing: [(other, "Usage pane charts")])
        #expect(when?.after == other && when?.at == nil)
        #expect(ArmedSend.line(try! #require(when)) == "Armed: sends “Now the docs” when “Usage pane charts” finishes")
        #expect(ArmedSend.later("nonsense", text: "x", now: now) == nil)
    }

    @Test func sendWhenGoesAtTheOtherSessionsTurnEnd() async throws {
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, armedSends: true)
        let a = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/a"))
        let b = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/b"))
        try await store.send("Build the charts", to: a)
        store.arm(ArmedSend(text: "Now the docs", at: nil, after: a, afterTitle: "charts"), for: b)
        for _ in 0..<50 { await Task.yield() }
        #expect(made[1].sent.isEmpty, "not before it finishes")
        made[0].feed.yield(.turnEnded(TurnSummary()))
        await soon { made[1].sent.contains { $0.contains("Now the docs") } }
        #expect(made[1].sent.contains { $0.contains("Now the docs") })
        #expect(store.sessions.first { $0.id == b }?.armed == nil)
    }
}
