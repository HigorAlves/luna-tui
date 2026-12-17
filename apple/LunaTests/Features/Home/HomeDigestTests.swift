import Testing
import LunaDesign
import Foundation
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The Digest line on return (NotchDecisions 7) and Home's hero, quiet day
/// and ready ticket (NotchHome).
struct HomeDigestTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    /// Home seen at 0, the island closed; 40 minutes later the user opens it onto Home.
    private func seenAtZero() -> HomeDigest {
        var d = HomeDigest(seenAt: at(0))
        d.pointer(true, at: at(0))
        d.island(open: true, home: true, at: at(0))
        d.island(open: false, home: true, at: at(0))
        d.pointer(false, at: at(0))
        return d
    }

    @Test func aReturnAfterAnAbsenceSaysWhatHappened() {
        var d = seenAtZero()
        d.note(.finished("luna"), at: at(5))
        d.note(.pullRequest("#27 is ready to merge"), at: at(12))
        d.note(.held, at: at(15))
        d.note(.held, at: at(18))
        d.pointer(true, at: at(40))
        d.island(open: true, home: true, at: at(40))
        #expect(d.line == "While you were away: luna finished · #27 is ready to merge · 2 messages held")
        d.island(open: false, home: true, at: at(41))
        #expect(d.line == nil, "said once: closing puts it away")
        d.island(open: true, home: true, at: at(42))
        #expect(d.line == nil, "and it is not said again")
    }

    @Test func aShortCloseIsNoAbsence() {
        var d = seenAtZero()
        d.note(.finished("luna"), at: at(2))
        d.pointer(true, at: at(5))
        d.island(open: true, home: true, at: at(5))
        #expect(d.line == nil)
    }

    @Test func nothingHappenedSaysNothing() {
        var d = HomeDigest(seenAt: at(-20))
        d.note(.finished("before"), at: at(-10))
        d.pointer(true, at: at(0))
        d.island(open: true, home: true, at: at(0))
        d.island(open: false, home: true, at: at(0))
        d.pointer(false, at: at(0))
        d.pointer(true, at: at(60))
        d.island(open: true, home: true, at: at(60))
        #expect(d.line == nil, "what happened before Home was last seen is not news")
    }

    /// An approval opens the Inbox with nobody there, its release puts it away
    /// onto Home and the island closes: no one saw anything, so the absence
    /// goes on and the line, when the user comes back, covers all of it.
    @Test func anOpeningNobodySawIsNoReturn() {
        var d = seenAtZero()
        d.note(.finished("luna"), at: at(10))
        d.island(open: true, home: false, at: at(30))
        d.island(open: true, home: true, at: at(31))
        #expect(d.line == nil, "Home on screen with nobody there says nothing")
        d.island(open: false, home: true, at: at(32))
        d.note(.held, at: at(35))
        d.pointer(true, at: at(36))
        d.island(open: true, home: true, at: at(36))
        #expect(d.line == "While you were away: luna finished · 1 message held",
                "the unasked opening neither ended the absence nor cut the line")
    }

    /// The pointer arriving on an island that opened by itself is a return.
    @Test func thePointerArrivingIsTheReturn() {
        var d = seenAtZero()
        d.note(.finished("luna"), at: at(10))
        d.island(open: true, home: true, at: at(30))
        #expect(d.line == nil)
        d.pointer(true, at: at(31))
        #expect(d.line == "While you were away: luna finished")
    }

    /// The hotkey or the menu opens Home with the pointer elsewhere: the user's own opening.
    @Test func theUsersOwnOpeningIsTheReturn() {
        var d = seenAtZero()
        d.note(.finished("luna"), at: at(10))
        d.island(open: true, home: true, at: at(30))
        d.looked(at: at(30))
        #expect(d.line == "While you were away: luna finished")
    }

    /// Back onto another tab first: the line waits for Home, and is said there once.
    @Test func aReturnOntoAnotherTabKeepsTheLineForHome() {
        var d = seenAtZero()
        d.note(.finished("luna"), at: at(10))
        d.pointer(true, at: at(40))
        d.island(open: true, home: false, at: at(40))
        #expect(d.line == nil, "only Home says it")
        d.island(open: true, home: true, at: at(41))
        #expect(d.line == "While you were away: luna finished")
        d.island(open: true, home: false, at: at(42))
        d.island(open: true, home: true, at: at(43))
        #expect(d.line == nil, "Home has said it")
    }

    /// Watching the Sessions tab for an hour is no absence.
    @Test func aLongLookAtAnotherTabIsNoAbsence() {
        var d = seenAtZero()
        d.pointer(true, at: at(1))
        d.island(open: true, home: false, at: at(1))
        d.note(.finished("luna"), at: at(30))
        d.island(open: false, home: false, at: at(61))
        d.island(open: true, home: true, at: at(62))
        #expect(d.line == nil)
    }

    @Test func severalAreCounted() {
        let e: [HomeDigest.Entry] = [.init(kind: .finished("a"), at: t0), .init(kind: .finished("b"), at: t0),
                                     .init(kind: .pullRequest("x"), at: t0), .init(kind: .pullRequest("y"), at: t0), .init(kind: .held, at: t0)]
        #expect(HomeDigest.line(e) == "While you were away: 2 sessions finished · 2 pull requests moved · 1 message held")
        #expect(HomeDigest.line([.init(kind: .finished("a"), at: t0), .init(kind: .finished("a"), at: t0)])
                == "While you were away: a finished 2 turns")
    }

    @Test func itKeepsADayAtMost() {
        var d = HomeDigest()
        d.note(.held, at: at(0))
        d.note(.held, at: at(25 * 60))
        #expect(d.entries.count == 1)
        for k in 0..<80 { d.note(.held, at: at(25 * 60 + Double(k))) }
        #expect(d.entries.count == HomeDigest.keepCount)
    }

    @MainActor @Test func theIslandMarksTheAbsence() {
        let state = IslandState.shared
        let saved = (state.mode, state.view, state.digest)
        defer { state.digest = saved.2; state.setView(saved.1); state.setMode(saved.0) }
        state.setMode(.compact)
        state.setView(.overview)
        state.digest = HomeDigest(seenAt: Date().addingTimeInterval(-3600))
        state.digest.note(.held, at: Date().addingTimeInterval(-60))
        state.setMode(.expanded)
        #expect(state.digestLine == nil, "opened with nobody there")
        state.digest.looked()
        #expect(state.digestLine == "While you were away: 1 message held", "the island's mode and view reach the digest")
        state.setView(.claude)
        #expect(state.digestLine == nil, "Home has said it")
    }

    // MARK: Home's hero and quiet day

    private func session(_ state: BotState = .working, cwd: String = "/Users/me/Developer/luna-notch") -> AgentTask {
        var t = AgentTask(id: "claude_s1", name: "luna-notch", color: "#EC4899", state: state, steps: ["Read A", "Edit HookServer.swift"], source: .claudeCode)
        t.sessionCwd = cwd
        return t
    }

    @Test func aBoardRunsHeroNamesItsPhaseAndProject() {
        var b = Board()
        var t = BoardTask(number: 4, title: "Hook state hardening", columnId: BoardStage.build.rawValue, order: 1)
        var run = BoardRun(id: UUID(), agentSessionId: "s1", kind: .claudeCode, startedAt: t0)
        run.phase = "implement"; run.phaseIndex = 3; run.totalPhases = 5
        t.runs = [run]
        b.tasks = [t]
        let ticket = HomeNow.ticket(forTask: "claude_s1", board: b)
        #expect(ticket?.title == "Hook state hardening")
        let h = HomeNow.hero(session(), ticket: ticket, board: b, phaseNames: ["triage", "plan", "implement", "verify", "ship"])
        #expect(h.kicker == "IMPLEMENTING · phase 3 of 5" && h.title == "Hook state hardening" && h.project == "luna-notch")
        #expect(h.phases.count == 5 && h.current == 3 && h.step == "Edit HookServer.swift")
    }

    @Test func aPlainSessionShowsItsStateOnly() {
        let h = HomeNow.hero(session(), ticket: nil, board: Board(), phaseNames: [])
        #expect(h.kicker == "WORKING" && h.phases.isEmpty && h.current == nil && h.title == "luna-notch" && h.project == nil)
        #expect(HomeNow.ticket(forTask: "claude_s1", board: Board()) == nil)
    }

    @Test func phasesReadAsWhatTheRunIsDoing() {
        #expect(HomeNow.phaseWord("implement") == "IMPLEMENTING")
        #expect(HomeNow.phaseWord("plan") == "PLANNING")
        #expect(HomeNow.phaseWord("qa") == "QA" && HomeNow.phaseWord("Reviewing") == "REVIEWING")
    }

    @Test func theQuietDayCountsWhatShipped() {
        let today = "2026-10-30"
        let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 12))!
        var b = Board()
        var a = BoardTask(number: 1, title: "Usage pane charts", columnId: BoardStage.done.rawValue, order: 1)
        a.completedAt = noon; a.runs = [BoardRun(id: UUID(), agentSessionId: "x", kind: .claudeCode, startedAt: noon)]
        var c = BoardTask(number: 2, title: "Groceries", columnId: BoardStage.done.rawValue, order: 2)
        c.completedAt = noon
        b.tasks = [a, c]
        let day = HomeNow.day(board: b, today: today, focusedMinutes: 100, spentUSD: 8.4,
                              lastFinished: .init(name: "Usage pane charts", at: noon.addingTimeInterval(-300)), now: noon)
        #expect(day.shipped == 1, "an agent ran it: shipped; a chore done is not")
        #expect(day.last == "Usage pane charts finished 5 m ago")
        #expect(HomeNow.quietLine(shipped: 2) == "All quiet. Two shipped today.")
        #expect(HomeNow.quietLine(shipped: 0) == "All quiet.")
        #expect(HomeNow.dollars(8.4) == "$8.40")
    }

    /// "Nothing running" is nothing at work or waiting on you: an idle
    /// terminal session, or one that finished, leaves Home on the quiet day.
    @Test func onlySessionsWorkingOrWaitingRun() {
        let idle = session(.idle), done = session(.finished), working = session(.working), asking = session(.approval)
        #expect(HomeNow.running([idle, done]).isEmpty)
        #expect(HomeNow.running([idle, working, asking, done]).map(\.state) == [.working, .approval])
        #expect(SessionsCard.Layout.of(HomeNow.running([idle])) == .quiet)
        #expect(SessionsCard.Layout.of(HomeNow.running([idle, working])) == .hero(working))
    }

    /// What a Start pressed in the notch came to, read off `RunController` after the click.
    @Test func aNotchStartSaysWhatItCameTo() {
        let id = UUID(), other = UUID()
        #expect(HomeNow.startOutcome(id, gateAsks: id, error: nil, queued: []) == .asks, "the gate's question: the window's sheet")
        #expect(HomeNow.startOutcome(id, gateAsks: nil, error: (id, "No slot."), queued: []) == .refused("No slot."))
        #expect(HomeNow.startOutcome(id, gateAsks: nil, error: nil, queued: [other, id]) == .queued)
        #expect(HomeNow.startOutcome(id, gateAsks: other, error: (other, "x"), queued: [other]) == .started,
                "another ticket's question or error is not this one's")
    }

    @Test func theMostPressingIntakeTicketIsOffered() {
        var b = Board()
        func t(_ n: Int, _ p: BoardPriority, _ column: String = BoardStage.intake.rawValue) -> BoardTask {
            var x = BoardTask(number: n, title: "T\(n)", columnId: column, order: Double(n)); x.priority = p; return x
        }
        b.tasks = [t(1, .low), t(2, .high), t(3, .urgent, BoardStage.plan.rawValue), t(4, .high)]
        #expect(HomeNow.readyTicket(board: b) { _ in true }?.number == 2, "priority first, then the board's order")
        #expect(HomeNow.readyTicket(board: b) { $0.number != 2 }?.number == 4, "only what Start can run here")
        #expect(HomeNow.readyTicket(board: b) { _ in false } == nil)
    }

    /// Closed, one session working shows "3/5 · 1:12": its run's phase reaches the rung.
    @MainActor @Test func oneRunsPhaseReachesTheClosedRung() {
        let store = BoardStore.shared
        let saved = store.board
        defer { store.update { $0 = saved } }
        store.update { $0 = Board() }
        let t = store.addTask(title: "Hook state hardening", column: BoardStage.build.rawValue)
        store.edit(t.id) { t in
            var run = BoardRun(id: UUID(), agentSessionId: "hook", kind: .claudeCode, startedAt: Date())
            run.phaseIndex = 3; run.totalPhases = 5
            t.runs = [run]
        }
        let phases = IslandState.shared.runPhases()
        #expect(phases["claude_hook"] == CompactRung.Phase(index: 3, total: 5))
        var s = AgentTask(id: "claude_hook", name: "luna", color: "#EC4899", state: .working, steps: [], source: .claudeCode)
        s.turnStartedAt = Date().addingTimeInterval(-72)
        let rung = CompactRung.pick(.init(sessions: [s], phases: phases))
        guard case .working(_, 1, let phase) = rung else { Issue.record("not working"); return }
        #expect(phase.flatMap(CompactNowSlot.workingPrefix) == "3/5 · ")
    }
}
