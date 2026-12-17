import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// It has gone quiet (Labs: Session tools, GxAutomation pin 41): a working
/// session with no event for 8 minutes (a running command with no output
/// counts) is quiet; one one-shot timer per working session, put off by each
/// event, never a poll. Telling you fits; the nudge is your click.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct StallWatchTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func eightMinutesWithNothingIsQuiet() {
        #expect(StallWatch.quietAfter == 8 * 60)
        #expect(!StallWatch.isQuiet(working: true, lastEvent: now.addingTimeInterval(-479), now: now))
        #expect(StallWatch.isQuiet(working: true, lastEvent: now.addingTimeInterval(-480), now: now))
        #expect(!StallWatch.isQuiet(working: false, lastEvent: now.addingTimeInterval(-3600), now: now), "only a working session")
        #expect(StallWatch.remaining(lastEvent: now.addingTimeInterval(-300), now: now) == 180)
        #expect(StallWatch.remaining(lastEvent: now.addingTimeInterval(-900), now: now) == 0)
    }

    @Test func theCardSaysHowLongAndWhatRunsStill() {
        #expect(StallWatch.title(since: now.addingTimeInterval(-8 * 60), now: now) == "No output for 8 minutes")
        #expect(StallWatch.title(since: now.addingTimeInterval(-61), now: now) == "No output for 1 minute")
        var run = ToolRecord(id: "t1", kind: .command, label: "Run · xcodebuild test", detail: "xcodebuild test")
        run.startedAt = now.addingTimeInterval(-600)
        let line = StallWatch.lastLine([AgentMessage(role: .tool, text: run.label, tool: run)])
        #expect(line?.hasPrefix("Last: Run xcodebuild test, started ") == true)
        #expect(line?.hasSuffix(", still running.") == true)
        #expect(StallWatch.lastLine([AgentMessage(role: .assistant, text: "Looking.")]) == nil)
    }

    @Test func aQuietSessionJoinsTheInboxWithItsThreeButtons() throws {
        var s = InboxQueue.Sources(now: now)
        s.quiet = [StallWatch.Quiet(session: UUID(), who: "Claude Code in Usage pane", project: "luna-notch",
                                    since: now.addingTimeInterval(-480), last: nil)]
        let entries = InboxQueue.entries(s)
        let e = try #require(entries.first)
        #expect(e.kind == .quiet)
        #expect(NeedsYou(entries: entries).count == 1, "the rung shows it as it shows a waiting session")
        #expect(InboxQueue.buttons(e).map(\.action) == [.askWhere, .stopTurn, .keepWaiting])
        #expect(!e.kind.blocksAnAgent, "the notch never opens unasked for it")
    }

    @Test func aWorkingSessionWithNoEventGoesQuietAndAnEventWakesIt() async throws {
        let fake = FakeTransport()
        let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000)), sleeper = ManualSleeper()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, stallAfter: 0.15,
                                      stallNow: { clock.now }, stallSleep: { await sleeper.sleep($0) })
        /// The quiet time passes: the clock moves on and the wait ends.
        func lapse() async {
            await soon { sleeper.waitingCount == 1 }
            clock.now = clock.now.addingTimeInterval(1)
            sleeper.fire()
        }
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/q"))
        try await store.send("Run the suite", to: id)
        #expect(store.sessions.first?.status == .working)
        #expect(store.quiet[id] == nil, "not before the quiet time")
        await lapse()
        await soon { store.quiet[id] != nil }
        #expect(store.quiet[id] != nil)
        fake.feed.yield(.textDelta("Still going."))
        await soon { store.quiet[id] == nil }
        #expect(store.quiet[id] == nil, "any event puts it off")
        // A text piece alone does not start the wait again once it has ended; the next other event does.
        fake.feed.yield(.usage(usedTokens: 10, contextWindow: nil))
        await lapse()
        await soon { store.quiet[id] != nil }
        store.keepWaiting(id)
        #expect(store.quiet[id] == nil)
        // Ask where it is: the nudge, steered into the turn under way.
        await lapse()
        await soon { store.quiet[id] != nil }
        await store.askWhereItIs(id)
        #expect(fake.steered.last?.0.contains(StallWatch.nudge) == true)
        #expect(store.quiet[id] == nil)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions.first?.status == .idle }
        clock.now = clock.now.addingTimeInterval(3600)
        sleeper.fire()
        for _ in 0..<50 { await Task.yield() }
        #expect(store.quiet[id] == nil, "a session at rest is never quiet")
    }

    private final class Clock { var now: Date; init(_ now: Date) { self.now = now } }
}
