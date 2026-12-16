import Testing
import Foundation
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Focus tab's decisions (docs/design/island/island-redesign.html, "Focus"):
/// what it focuses on, who pairs beside it, what quiet focus holds and lets
/// through, the recap, the week, the keys; and the engine's Done early and
/// "+10 m".
@MainActor
@Suite(.serialized)
struct FocusTests {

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

    // MARK: - Focus on

    @Test func focusOnPicksTodaysApprovedTicketsMostPressingFirst() {
        let (b, _) = board()
        let list = FocusPick.tickets(board: b, today: "2026-11-02").map(\.number)
        #expect(list == [47, 51, 48, 45], "today's first, then due, then priority, then order; never Build")
        #expect(FocusPick.ticket(chosen: nil, board: b, today: "2026-11-02")?.number == 47)
        let chosen = b.tasks.first { $0.number == 45 }!.id
        #expect(FocusPick.ticket(chosen: chosen, board: b, today: "2026-11-02")?.number == 45)
    }

    @Test func aPairIsAnotherTicketStartCanRunWithNoRunGoing() {
        let (b, _) = board()
        let focus = b.tasks.first { $0.number == 47 }!.id
        let pairs = FocusPick.pairs(board: b, today: "2026-11-02", focus: focus,
                                    canStart: { $0.number != 51 }, running: { $0.number == 48 })
        #expect(pairs.map(\.number) == [45])
        #expect(FocusPick.pair(chosen: nil, candidates: pairs)?.number == 45)
        #expect(FocusPick.pairs(board: b, today: "2026-11-02", focus: focus, canStart: { _ in false }, running: { _ in false }).isEmpty,
                "the App Store build, or no folder: nothing pairs")
    }

    // MARK: - Words

    @Test func theCycleAndLengthsReadAsTheBoardWritesThem() {
        #expect(FocusWords.cycle(index: 2, of: 4) == "3rd of 4")
        #expect(FocusWords.ordinal(1) == "1st" && FocusWords.ordinal(12) == "12th" && FocusWords.ordinal(22) == "22nd")
        #expect(FocusWords.length(seconds: 25 * 60) == "25 m")
        #expect(FocusWords.length(seconds: 65 * 60) == "1 h 05 m")
        #expect(FocusWords.length(seconds: 120 * 60) == "2 h")
        var t = BoardTask(number: 47, title: "x", columnId: BoardStage.plan.rawValue, order: 1)
        t.checklist = [BoardCheck(text: "a", done: true), BoardCheck(text: "b"), BoardCheck(text: "c")]
        t.actualSeconds = 47 * 60
        #expect(FocusWords.progress(t, plus: 18 * 60) == "1 of 3 subtasks · 1 h 05 m on it so far")
    }

    // MARK: - The gate

    @Test func quietFocusHoldsRequestsOnlyWhileFocusing() {
        #expect(!FocusGate.holdsRequests(FocusRules(), focusing: true), "off by default: approvals open the notch as always")
        #expect(FocusGate.holdsRequests(FocusRules(quiet: true), focusing: true))
        #expect(!FocusGate.holdsRequests(FocusRules(quiet: true), focusing: false))
    }

    @Test func anAgentBlockedTenMinutesGetsThrough() {
        let rules = FocusRules(quiet: true)
        let since = Date(timeIntervalSince1970: 0)
        #expect(!FocusGate.requestGetsThrough(heldSince: since, now: since.addingTimeInterval(599), rules: rules))
        #expect(FocusGate.requestGetsThrough(heldSince: since, now: since.addingTimeInterval(600), rules: rules))
        #expect(FocusGate.releaseAt(heldSince: [since.addingTimeInterval(60), since], rules: rules) == since.addingTimeInterval(600))
        var off = rules; off.blockedAgents = false
        #expect(FocusGate.releaseAt(heldSince: [since], rules: off) == nil)
    }

    @Test func p0MessagesAndVIPsGetThrough() {
        let rules = FocusRules()
        #expect(FocusGate.messageGetsThrough(priority: .p0, vip: false, rules: rules))
        #expect(FocusGate.messageGetsThrough(priority: .p2, vip: true, rules: rules))
        #expect(!FocusGate.messageGetsThrough(priority: .p1, vip: false, rules: rules))
        #expect(!FocusGate.messageGetsThrough(priority: .p0, vip: true, rules: FocusRules(p0Messages: false, vips: false)))
    }

    @Test func aMeetingGetsThroughItsMinutesBefore() {
        let now = Date(timeIntervalSince1970: 0)
        let e = CalendarEventItem(id: "standup", title: "Standup", startDate: now.addingTimeInterval(1200),
                                  endDate: now.addingTimeInterval(2100), isAllDay: false, colorHex: "#3B82F6")
        let alert = FocusGate.meetingAlert(events: [e], now: now, rules: FocusRules())
        #expect(alert?.id == "standup" && alert?.at == now.addingTimeInterval(900))
        #expect(FocusGate.meetingAlert(events: [e], now: now, rules: FocusRules(meetingsSoon: false)) == nil)
    }

    @Test func theBubbleAndHeaderSayWhatIsHeld() {
        #expect(FocusGate.note(held: 3) == "3 held")
        #expect(FocusGate.note(held: 0) == nil)
        #expect(FocusGate.headerWords(quiet: true, held: 3) == "quiet · 3 held")
        #expect(FocusGate.headerWords(quiet: false, held: 3) == nil)
    }

    @Test func rulesReadWithTheirDefaults() throws {
        let read = try JSONDecoder().decode(FocusRules.self, from: Data(#"{"quiet":true}"#.utf8))
        #expect(read == FocusRules(quiet: true))
        #expect(read.tokens == ["P0 messages", "VIPs", "an agent blocked 10 m+", "meetings in 5 m"])
    }

    @Test func aSavedConfigKeepsItsLengthsAndNeverChains() throws {
        let saved = #"{"focusMinutes":50,"shortBreakMinutes":10,"longBreakMinutes":20,"sessionsBeforeLongBreak":3,"autoChain":true}"#
        let read = try JSONDecoder().decode(PomodoroConfig.self, from: Data(saved.utf8))
        #expect(read.focusMinutes == 50 && read.sessionsBeforeLongBreak == 3)
        #expect(!read.autoChain, "the break starts on ↩, the next focus never by itself")
        #expect(read.dailyGoalMinutes == 120)
    }

    // MARK: - Held

    @Test func heldRowsCountBySourceAndPriority() {
        let now = Date(timeIntervalSince1970: 1000)
        let held = [FocusHeld(id: "a", kind: .approval, source: "Codex", since: now.addingTimeInterval(-360)),
                    FocusHeld(id: "s1", kind: .message, source: "Slack", priority: "P2", since: now),
                    FocusHeld(id: "s2", kind: .message, source: "Slack", priority: "P3", since: now)]
        let rows = FocusHeld.rows(held, now: now)
        #expect(rows == [.init(kind: .approval, title: "1 approval", detail: "Codex · 6 m"),
                         .init(kind: .message, title: "2 messages", detail: "P2 · Slack")])
        #expect(FocusHeld.sentence(held) == "1 approval and 2 messages were held for you")
        #expect(FocusHeld.sentence([]) == nil)
    }

    // MARK: - The recap

    @Test func theRecapSaysWhatYouDidAndBesideYou() {
        let pair = FocusPairOutcome(ticket: "LUNA-45", agent: "Claude", state: .finished, stage: "Build", pullRequest: 29)
        let recap = FocusRecap.make(seconds: 1500, ticket: "LUNA-47", ticked: 2, completedFocus: 3, cycle: 4,
                                    pair: pair, held: [], breakMinutes: 5)
        #expect(recap.index == 3 && recap.total == 4)
        #expect(recap.headline == "25 m on LUNA-47 · 2 subtasks ticked")
        #expect(pair.line == "Claude finished Build on LUNA-45 · PR #29 opened")
        #expect(FocusRecap.make(seconds: 1500, ticket: nil, ticked: 0, completedFocus: 4, cycle: 4, pair: nil, held: [], breakMinutes: 15).index == 4)
        #expect(FocusPairOutcome(ticket: "LUNA-45", agent: "Codex", state: .waiting).line == "Codex waits for you on LUNA-45")
    }

    // MARK: - Screens and keys

    @Test func eachMomentHasItsCard() {
        #expect(FocusScreen.of(phase: .focus, isRunning: false, focusInProgress: false, breakWaits: false, hasRecap: false) == .before)
        #expect(FocusScreen.of(phase: .focus, isRunning: false, focusInProgress: true, breakWaits: false, hasRecap: false) == .running, "paused")
        #expect(FocusScreen.of(phase: .shortBreak, isRunning: false, focusInProgress: false, breakWaits: true, hasRecap: true) == .recap)
        #expect(FocusScreen.of(phase: .shortBreak, isRunning: false, focusInProgress: false, breakWaits: true, hasRecap: false) == .before)
        #expect(FocusScreen.of(phase: .longBreak, isRunning: true, focusInProgress: false, breakWaits: false, hasRecap: false) == .onBreak)
    }

    @Test func returnStartsAndSpacePauses() {
        #expect(FocusKeys.action(code: 36, modifiers: [], screen: .before) == .startFocus)
        #expect(FocusKeys.action(code: 36, modifiers: [], screen: .recap) == .startBreak)
        #expect(FocusKeys.action(code: 49, modifiers: [], screen: .running) == .toggle)
        #expect(FocusKeys.action(code: 36, modifiers: [], screen: .running) == nil, "↩ never stops a focus")
        #expect(FocusKeys.action(code: 36, modifiers: [.command], screen: .before) == nil)
        #expect(FocusKeys.action(code: 49, modifiers: [], screen: .before) == nil)
    }

    // MARK: - The engine

    @Test func aFocusEndsIntoABreakThatWaitsForReturn() {
        let (e, clock) = engine()
        e.startFocus()
        clock.advance(25 * 60 + 1)
        e.tick()
        #expect(e.phase == .shortBreak && !e.isRunning && e.breakWaits, "the break starts on ↩")
        #expect(e.lastEnded?.completed == true && e.lastEnded?.seconds == 1500)
        e.start()
        clock.advance(5 * 60 + 1)
        e.tick()
        #expect(e.phase == .focus && !e.isRunning, "the next focus never starts by itself")
    }

    @Test func doneEarlyCountsTheFocusAndWaitsForTheBreak() {
        let (e, clock) = engine()
        let task = UUID()
        var recorded: [(TimeInterval, UUID?)] = []
        e.onFocusRecorded = { recorded.append(($0, $1)) }
        e.startFocus(task: task)
        clock.advance(600)
        e.finishEarly()
        #expect(e.phase == .shortBreak && e.breakWaits && e.completedFocus == 1)
        #expect(recorded.count == 1 && abs(recorded[0].0 - 600) < 0.01 && recorded[0].1 == task)
        #expect(e.lastEnded?.completed == true && e.taskId == task)
    }

    @Test func tenMoreMinutesMovesTheBreakLaterAndCountsTheFocusOnce() {
        let (e, clock) = engine()
        let task = UUID()
        e.startFocus(task: task)
        clock.advance(25 * 60 + 1)
        e.tick()
        #expect(e.completedFocus == 1)
        e.extend(minutes: 10)
        #expect(e.phase == .focus && e.isRunning && e.taskId == task && e.completedFocus == 0)
        #expect(abs(e.remaining - 600) < 0.01)
        clock.advance(601)
        e.tick()
        #expect(e.phase == .shortBreak && e.completedFocus == 1, "one focus, not two")
        #expect(e.lastEnded?.seconds == 600)
    }

    @Test func stopIsAnEndThatIsNotDone() {
        let (e, clock) = engine()
        e.start()
        clock.advance(120)
        e.stop()
        #expect(e.lastEnded?.completed == false && e.phase == .focus && !e.breakWaits)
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

    // MARK: - The week

    @Test func theWeekSplitsEachDayByProject() {
        var b = Board()
        let luna = BoardProject(name: "luna-notch", prefix: "LUNA"), panda = BoardProject(name: "pandacode", prefix: "PC")
        b.projects = [luna, panda]
        var t1 = BoardTask(number: 1, title: "a", columnId: BoardStage.build.rawValue, order: 1); t1.projectId = luna.id
        t1.focusLog = ["2026-11-02": 40 * 60]
        var t2 = BoardTask(number: 2, title: "b", columnId: BoardStage.build.rawValue, order: 2); t2.projectId = panda.id
        t2.focusLog = ["2026-11-02": 20 * 60, "2026-11-03": 60]
        b.tasks = [t1, t2]
        let store = FocusStore(days: [FocusDay(date: "2026-11-02", minutes: 75, sessions: 3)])
        // 2026-11-04 is a Wednesday: the week runs Monday 2 to Sunday 8.
        let days = FocusWeek.days(store: store, board: b, today: "2026-11-04")
        #expect(days.map(\.date).first == "2026-11-02" && days.count == 7 && days[2].isToday && days[3].isFuture)
        #expect(days[0].segments.map(\.minutes) == [40, 20, 15], "each project, then focus on no ticket")
        #expect(days[0].segments.map(\.projectId) == [luna.id, panda.id, nil])
        #expect(days[1].minutes == 1, "a ticket's log counts even before the history syncs")
        #expect(FocusWeek.legend(days, board: b).map(\.name) == ["luna-notch", "pandacode"])
        #expect(FocusWeek.scale(days, goalMinutes: 120) == 120)
        #expect(FocusWeek.goalWords(120) == "goal 2 h" && FocusWeek.goalWords(0) == nil)
    }

    @Test func aTasksFocusLogKeepsThirtyDays() {
        var log: [String: Int] = [:]
        for d in 1...31 { log = BoardLogic.logFocus(60, on: String(format: "2026-10-%02d", d), in: log) }
        log = BoardLogic.logFocus(60, on: "2026-10-31", in: log)
        #expect(log.count == 30 && log["2026-10-01"] == nil && log["2026-10-31"] == 120)
    }

    @Test func quietFocusKeepsWhatNeedsYouOffTheRung() {
        var i = CompactRung.Inputs()
        i.needsYou = NeedsYou(approvals: 1)
        #expect(CompactRung.pick(i) == .needsYou(count: 1, lit: false))
        i.quietFocus = true
        i.focusRunning = true
        #expect(CompactRung.pick(i) != .needsYou(count: 1, lit: false), "it waits in the bubble's count")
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

    @Test func aSecondMeetingInALongFocusIsFound() {
        let now = Date(timeIntervalSince1970: 0)
        func e(_ id: String, _ minutes: Double) -> CalendarEventItem {
            CalendarEventItem(id: id, title: id, startDate: now.addingTimeInterval(minutes * 60),
                              endDate: now.addingTimeInterval(minutes * 60 + 1800), isAllDay: false, colorHex: "#3B82F6")
        }
        let alert = FocusGate.meetingAlert(events: [e("standup", 3), e("review", 40)], now: now, rules: FocusRules(), said: ["standup"])
        #expect(alert?.id == "review")
    }

    /// FocusSession waits by observation and one-shot timers, never a loop.
    @Test func theSessionHasNoTimerOrLoopAtRest() throws {
        let file = try #require(try LunaSources.all().first { $0.name == "FocusSession.swift" })
        #expect(!file.contains("repeats: true"))
        #expect(!file.contains("scheduledTimer"))
        #expect(!file.contains("while "), "no loop waiting on a clock")
        #expect(!file.contains("Task.sleep"))
    }
}

/// Carries a flag out of an `@Sendable` onChange closure.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
