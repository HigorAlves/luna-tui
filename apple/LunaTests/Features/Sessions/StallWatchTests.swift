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
@Suite(.timeLimit(.minutes(1)))
struct StallWatchTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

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
        #expect(StallWatch.nudge == "Are you stuck? Say where you are and what you're waiting on.")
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
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, stallAfter: 0.15)
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/q"))
        try await store.send("Run the suite", to: id)
        #expect(store.sessions.first?.status == .working)
        await eventually { store.quiet[id] != nil }
        #expect(store.quiet[id] != nil)
        fake.feed.yield(.textDelta("Still going."))
        await eventually { store.quiet[id] == nil }
        #expect(store.quiet[id] == nil, "any event puts it off")
        await eventually { store.quiet[id] != nil }
        store.keepWaiting(id)
        #expect(store.quiet[id] == nil)
        // Ask where it is: the nudge, steered into the turn under way.
        await eventually { store.quiet[id] != nil }
        await store.askWhereItIs(id)
        #expect(fake.steered.last?.0.contains(StallWatch.nudge) == true)
        #expect(store.quiet[id] == nil)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await eventually { store.sessions.first?.status == .idle }
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.quiet[id] == nil, "a session at rest is never quiet")
    }
}
