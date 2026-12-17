import Testing
import Foundation
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Focus session at work over the app's shared `IslandState` (its focus rules
/// and bubble note), which has a private init: these tests share it, so they run one
/// at a time and put back what they change. The pure decisions are in `FocusTests`.
@MainActor
@Suite(.serialized, .tags(.serial))
struct FocusSessionTests {

    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_767_225_600)
        var now: Date { lock.lock(); defer { lock.unlock() }; return t }
        func advance(_ seconds: TimeInterval) { lock.lock(); t += seconds; lock.unlock() }
    }

    private func engine(_ config: PomodoroConfig = PomodoroConfig()) -> (PomodoroEngine, TestClock) {
        let clock = TestClock()
        return (PomodoroEngine(config: config, history: nil, now: { clock.now }), clock)
    }

    private func board() -> (Board, project: BoardProject) {
        var b = Board()
        let p = BoardProject(name: "luna-notch", prefix: "LUNA")
        b.projects = [p]
        func t(_ n: Int, _ title: String, _ column: String, day: String? = nil, priority: BoardPriority = .none, due: Date? = nil) -> BoardTask {
            var x = BoardTask(number: n, title: title, columnId: column, priority: priority, order: Double(n))
            x.projectId = p.id; x.day = day; x.dueAt = due
            return x
        }
        b.tasks = [t(45, "Hook state", BoardStage.plan.rawValue),
                   t(47, "Session window redesign", BoardStage.plan.rawValue, day: "2026-11-02"),
                   t(48, "Urgent but not today", BoardStage.plan.rawValue, priority: .urgent),
                   t(50, "In build", BoardStage.build.rawValue, day: "2026-11-02"),
                   t(51, "Due soon", BoardStage.plan.rawValue, due: Date(timeIntervalSince1970: 1_700_000_000))]
        return (b, p)
    }

    // MARK: - The session

    @Test func theSessionRecapsAFinishedFocusAndCountsWhatItHeld() {
        let (e, clock) = engine()
        let session = FocusSession(engine: e)
        let saved = IslandState.shared.focusRules
        defer { IslandState.shared.focusRules = saved; IslandState.shared.focusBubbleNote = nil }
        IslandState.shared.focusRules = FocusRules(quiet: true)
        let (b, _) = board()
        session.startFocus(board: b, today: "2026-11-02", runs: RunController.shared)
        session.engineChanged(board: b)
        #expect(e.taskId == b.tasks.first { $0.number == 47 }!.id, "the most pressing of today's approved")
        #expect(session.focusing && session.holdsRequests)
        #expect(session.pairedTicket == nil, "Meanwhile is off until switched on")

        session.heldMessage(id: "slack:1", source: "Slack", priority: "P2")
        session.heldMessage(id: "slack:1", source: "Slack", priority: "P2")
        #expect(session.heldNow(queue: HookServer.HeldRequests()).count == 1, "each item once")

        clock.advance(25 * 60 + 1)
        e.tick()
        session.engineChanged(board: b)
        let recap = session.recap
        #expect(recap?.headline == "25 m on LUNA-47")
        #expect(recap?.heldLine == "1 message was held for you")
        #expect(!session.focusing)
        session.startBreak()
        #expect(session.recap == nil && e.isRunning && e.phase == .shortBreak)
        e.stop()
    }

    @Test func aHeldRequestJoinsTheCountOnlyInQuietFocus() {
        let (e, _) = engine()
        let session = FocusSession(engine: e)
        let saved = IslandState.shared.focusRules
        defer { IslandState.shared.focusRules = saved; IslandState.shared.focusBubbleNote = nil; e.stop() }
        let queue = HookServer.HeldRequests()
        queue.approvals = [ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls")]
        IslandState.shared.focusRules = FocusRules(quiet: false)
        e.start()
        session.engineChanged(board: Board())
        session.queueChanged(queue)
        #expect(session.heldNow(queue: queue).isEmpty, "not quiet: the notch opens for it as always")
        IslandState.shared.focusRules = FocusRules(quiet: true)
        session.queueChanged(queue)
        let held = session.heldNow(queue: queue)
        #expect(held.count == 1 && held.first?.kind == .approval && held.first?.source == "Claude Code")
        queue.approvals = []
        #expect(session.heldNow(queue: queue).isEmpty, "answered in the terminal: no longer held, never answered here")
    }

    // MARK: - What quiet focus held, shown once

    /// A session over its own queue, counting what it puts on screen.
    private func quietSession(quiet: Bool = true) -> (FocusSession, PomodoroEngine, TestClock, HookServer.HeldRequests, Box) {
        let (e, clock) = engine()
        let session = FocusSession(engine: e)
        let queue = HookServer.HeldRequests()
        let shown = Box()
        session.queue = { queue }
        session.surface = { shown.count += 1 }
        IslandState.shared.focusRules = FocusRules(quiet: quiet)
        session.rulesChanged()
        return (session, e, clock, queue, shown)
    }

    final class Box { var count = 0 }

    private func restoring(_ body: () -> Void) {
        let saved = IslandState.shared.focusRules
        defer { IslandState.shared.focusRules = saved; IslandState.shared.focusBubbleNote = nil }
        body()
    }

    /// Settings → Focus binds the rules directly: quiet switched off there
    /// shows what it held, as the Focus tab's toggle does.
    @Test func quietSwitchedOffAnywhereShowsWhatItHeld() {
        restoring {
            let (session, e, _, queue, shown) = quietSession()
            e.startFocus(); session.engineChanged(board: Board())
            queue.approvals = [ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls")]
            session.queueChanged(queue)
            #expect(session.heldNow(queue: queue).count == 1)
            let redrew = Flag()
            withObservationTracking { _ = session.heldNow(queue: queue) } onChange: { redrew.set() }
            IslandState.shared.focusRules.quiet = false        // as Settings' binding writes it
            session.rulesChanged()
            #expect(shown.count == 1, "shown once, never answered")
            #expect(session.heldNow(queue: queue).isEmpty && redrew.isSet, "what got through is observed: the count redraws")
            #expect(queue.approvals.count == 1, "still in the queue")
            session.rulesChanged()
            #expect(shown.count == 1, "never shown twice")
            e.stop()
        }
    }

    /// A focus that held nothing puts nothing on screen as it ends: an
    /// approval already up is not played again.
    @Test func aFocusThatHeldNothingShowsNothingAsItEnds() {
        restoring {
            let (session, e, clock, queue, shown) = quietSession(quiet: false)
            e.startFocus(); session.engineChanged(board: Board())
            queue.approvals = [ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls")]
            session.queueChanged(queue)
            e.stop(); session.engineChanged(board: Board())
            e.startFocus(); session.engineChanged(board: Board())
            clock.advance(25 * 60 + 1); e.tick(); session.engineChanged(board: Board())
            #expect(shown.count == 0)
        }
    }

    @Test func aStoppedQuietFocusShowsWhatItHeldOnce() {
        restoring {
            let (session, e, _, queue, shown) = quietSession()
            e.startFocus(); session.engineChanged(board: Board())
            queue.approvals = [ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls")]
            session.queueChanged(queue)
            e.stop(); session.engineChanged(board: Board())
            #expect(shown.count == 1)
            IslandState.shared.focusRules.quiet = false
            session.rulesChanged()
            #expect(shown.count == 1)
        }
    }

    /// A quiet focus run to its end opens its recap, not the Inbox: the
    /// recap's "See the N held" does, counting only what still waits.
    @Test func aFinishedQuietFocusLeavesWhatItHeldToItsRecap() {
        restoring {
            let (session, e, clock, queue, shown) = quietSession()
            e.startFocus(); session.engineChanged(board: Board())
            queue.approvals = [ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls"),
                               ApprovalInfo(sessionId: "t", tool: "Edit", command: "x")]
            session.queueChanged(queue)
            session.heldMessage(id: "github:1", source: "GitHub")
            session.heldMessage(id: "slack:1", source: "Slack", priority: "P2")
            clock.advance(25 * 60 + 1); e.tick()
            #expect(session.waitingHeld().count == 2, "as the focus ends, before the session hears it")
            #expect(FocusGate.recapOpens(requestPending: true, heldWaiting: 2))
            #expect(!FocusGate.recapOpens(requestPending: true, heldWaiting: 0), "a request already up stays up")
            #expect(FocusGate.recapOpens(requestPending: false, heldWaiting: 0))
            session.engineChanged(board: Board())
            #expect(shown.count == 0 && session.recap != nil && session.recapWaits)
            #expect(session.recap?.held.count == 4, "the recap's line tells all it held")
            #expect(session.heldForInbox().count == 3)
            queue.approvals.removeFirst()                    // answered in the terminal
            #expect(session.waitingHeld().count == 1)
            #expect(session.heldForInbox().map(\.id) == [session.waitingHeld()[0].id, "slack:1"],
                    "the button counts what still waits for the Inbox, never one answered or a GitHub line")
            session.startBreak()
            #expect(!session.recapWaits)
            e.stop()
        }
    }

    /// The stopwatch over a quiet focus: what it held is still held, counted
    /// and timed, never dropped from the count.
    @Test func aNewFocusOverAQuietOneKeepsWhatItHeld() {
        restoring {
            let (session, e, clock, queue, shown) = quietSession()
            e.startFocus(); session.engineChanged(board: Board())
            queue.approvals = [ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls")]
            session.queueChanged(queue)
            let since = session.heldNow(queue: queue).first?.since
            clock.advance(120)
            e.startStopwatch(); session.engineChanged(board: Board())
            #expect(shown.count == 0)
            #expect(session.heldNow(queue: queue).map(\.since) == [since].compactMap { $0 }, "its ten minutes still run from when it came")
            e.stop()
        }
    }

    /// A request waiting as a quiet focus begins is held like one that comes during it.
    @Test func aRequestWaitingAsAQuietFocusBeginsIsHeldToo() {
        restoring {
            let (session, e, _, queue, _) = quietSession()
            queue.questions = [PendingQuestion(sessionId: "s", header: "Pick", question: "Which?", options: ["A", "B"])]
            e.startFocus(); session.engineChanged(board: Board())
            #expect(session.heldNow(queue: queue).map(\.kind) == [.question])
            e.stop()
        }
    }

    // MARK: - An offer

    @Test func anOfferPicksItsTicketAndNeverPairs() {
        let session = FocusSession(engine: PomodoroEngine(history: nil))
        session.pairOn = true
        let ticket = UUID()
        session.offer(BoardFocusBlock(day: "2026-11-02", startMinute: 600, minutes: 30, taskId: ticket))
        #expect(session.chosenTicket == ticket && !session.pairOn && session.offered?.taskId == ticket)
    }
}

/// Carries a flag out of an `@Sendable` onChange closure.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
