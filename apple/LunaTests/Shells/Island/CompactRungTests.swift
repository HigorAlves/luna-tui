import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The closed island's right side shows one thing: the first rung that
/// applies (docs/design/island/island-redesign.html, "Closed").
@Suite
struct CompactRungTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ state: BotState, started: TimeInterval? = nil) -> AgentTask {
        var t = AgentTask(id: "claude_\(UUID().uuidString)", name: "luna", color: "#EC4899", state: state,
                          steps: [], source: .claudeCode)
        t.turnStartedAt = started.map { now.addingTimeInterval(-$0) }
        return t
    }

    private func event(inMinutes m: Double, length: Double = 30, allDay: Bool = false, color: String? = "#F59E0B") -> CalendarEventItem {
        let start = now.addingTimeInterval(m * 60)
        return CalendarEventItem(id: UUID().uuidString, title: "Standup", startDate: start,
                                 endDate: start.addingTimeInterval(length * 60), isAllDay: allDay, colorHex: color)
    }

    private func limit(_ p: Int) -> RateLimitWindow {
        RateLimitWindow(kind: "five_hour", percentUsed: p, resetsAt: now.addingTimeInterval(3600))
    }

    private func pick(_ build: (inout CompactRung.Inputs) -> Void) -> CompactRung {
        var i = CompactRung.Inputs(now: now)
        build(&i)
        return CompactRung.pick(i)
    }

    private func needs(approvals: Int = 0, questions: Int = 0, board: Int = 0, reviews: Int = 0,
                       redChecks: Int = 0, p0: Int = 0) -> NeedsYou {
        NeedsYou(approvals: approvals, questions: questions, board: board, reviews: reviews,
                 redChecks: redChecks, p0Messages: p0)
    }

    // MARK: - 1 · Needs you

    @Test func anApprovalNeedsYou() {
        #expect(pick { $0.needsYou = needs(approvals: 1) } == .needsYou(count: 1, lit: false))
    }

    /// Approvals, questions, plans to approve, PRs to review, P0 messages: summed.
    @Test func everythingThatNeedsYouIsSummed() {
        #expect(pick { $0.needsYou = needs(approvals: 2, questions: 1, board: 1, reviews: 2, p0: 1) }
                == .needsYou(count: 7, lit: true))
    }

    /// A P0 message or a red check lights the rung, never during focus.
    @Test func alarmsLightTheRungButNotDuringFocus() {
        #expect(pick { $0.needsYou = needs(board: 1) } == .needsYou(count: 1, lit: false))
        #expect(pick { $0.needsYou = needs(p0: 1) } == .needsYou(count: 1, lit: true))
        #expect(pick { $0.needsYou = needs(redChecks: 1) } == .needsYou(count: 1, lit: true))
        #expect(pick { $0.needsYou = needs(p0: 1); $0.focusRunning = true } == .needsYou(count: 1, lit: false))
    }

    /// A P0 (or a VIP's line) that Settings → Focus let through lights the
    /// rung, even in quiet focus, where the held approvals stay off it.
    @Test func aLineLetThroughFocusLightsTheRung() {
        #expect(pick { $0.needsYou = needs(p0: 1); $0.focusRunning = true; $0.letThrough = 1 } == .needsYou(count: 1, lit: true))
        #expect(pick { $0.needsYou = needs(approvals: 3, p0: 1); $0.focusRunning = true; $0.quietFocus = true; $0.letThrough = 1 }
                == .needsYou(count: 1, lit: true), "the let-through alone, never the three held")
        #expect(pick { $0.needsYou = needs(approvals: 3); $0.focusRunning = true; $0.quietFocus = true } == .rest(.nothing))
    }

    @Test func aLineLetThroughLastsItsFocusAndItsItem() {
        #expect(CompactRung.focusSaidIn(running: true, isFocus: true, focusID: 4) == 4)
        #expect(CompactRung.focusSaidIn(running: true, isFocus: false, focusID: 4) == nil, "said in a break")
        #expect(CompactRung.focusSaidIn(running: false, isFocus: true, focusID: nil) == nil)
        #expect(CompactRung.stillLetThrough(saidInFocus: 4, focusID: 4, open: true))
        #expect(!CompactRung.stillLetThrough(saidInFocus: 4, focusID: 4, open: false), "done")
        #expect(!CompactRung.stillLetThrough(saidInFocus: 4, focusID: 5, open: true), "another focus")
        #expect(!CompactRung.stillLetThrough(saidInFocus: 4, focusID: nil, open: true), "the focus ended")
        #expect(!CompactRung.stillLetThrough(saidInFocus: nil, focusID: nil, open: true))
    }

    // MARK: - Stopped

    @Test func anErrorStops() {
        #expect(pick { $0.sessions = [session(.error)] } == .error)
    }

    @Test func theLimitStopsUntilItResets() {
        #expect(pick { $0.sessions = [session(.ratelimit)]; $0.fiveHour = limit(100) }
                == .limited(resetsAt: now.addingTimeInterval(3600)))
    }

    // MARK: - 2 · Running

    @Test func workingShowsTheLongestTurnAndHowMany() {
        let r = pick { $0.sessions = [session(.working, started: 30), session(.thinking, started: 134), session(.idle)] }
        #expect(r == .working(since: now.addingTimeInterval(-134), count: 2, phase: nil))
    }

    /// One session whose harness reports its phase: "3/5 · 1:12".
    @Test func oneSessionCarriesItsPhase() {
        let one = session(.working, started: 72)
        let phase = CompactRung.Phase(index: 3, total: 5)
        #expect(pick { $0.sessions = [one]; $0.phases = [one.id: phase] }
                == .working(since: now.addingTimeInterval(-72), count: 1, phase: phase))
        let other = session(.working, started: 5)
        #expect(pick { $0.sessions = [one, other]; $0.phases = [one.id: phase] }
                == .working(since: now.addingTimeInterval(-72), count: 2, phase: nil), "several: the count alone")
    }

    // MARK: - 3 · Next

    @Test func aMeetingWithinTenMinutesShows() {
        #expect(pick { $0.events = [event(inMinutes: 8)] } == .meeting(minutes: 8, colorHex: "#F59E0B"))
        #expect(pick { $0.events = [event(inMinutes: 10)] } == .meeting(minutes: 10, colorHex: "#F59E0B"))
        #expect(pick { $0.events = [event(inMinutes: 7.5)] } == .meeting(minutes: 8, colorHex: "#F59E0B"))
    }

    @Test func aMeetingUnderwayReadsNow() {
        #expect(pick { $0.events = [event(inMinutes: -5)] } == .meeting(minutes: 0, colorHex: "#F59E0B"))
    }

    @Test func farMeetingsEndedOnesAndAllDayEventsDoNot() {
        #expect(pick { $0.events = [event(inMinutes: 11)] } == .rest(.nothing))
        #expect(pick { $0.events = [event(inMinutes: -40, length: 30)] } == .rest(.nothing))
        #expect(pick { $0.events = [event(inMinutes: -60, length: 24 * 60, allDay: true)] } == .rest(.nothing))
    }

    /// A timebox under way: the minutes left and how far through it is.
    @Test func aTimeboxShowsTimeLeftAndABar() {
        let box = PlanNow(taskId: UUID(), title: "Review PR #27", start: now.addingTimeInterval(-42 * 60),
                          end: now.addingTimeInterval(48 * 60))
        #expect(pick { $0.timebox = box } == .timebox(title: "Review PR #27", minutesLeft: 48, progress: 42.0 / 90))
        #expect(pick { $0.timebox = box; $0.events = [event(inMinutes: 5)] } == .meeting(minutes: 5, colorHex: "#F59E0B"),
                "a meeting inside ten minutes wins over a timebox")
    }

    // MARK: - The rest

    @Test func aFinishWhileClosedIsDone() {
        #expect(pick { $0.unseenFinished = true } == .done)
    }

    @Test func eightyPercentOfTheFiveHourWindowIsNearTheLimit() {
        #expect(pick { $0.fiveHour = limit(84) } == .nearLimit(percent: 84))
        #expect(pick { $0.fiveHour = limit(79) } == .rest(.nothing))
    }

    /// Focus is no rung: the timer has its bubble, and the rung stays free.
    @Test func focusLeavesTheRungFree() {
        #expect(pick { $0.focusRunning = true } == .rest(.nothing))
        #expect(pick { $0.focusRunning = true; $0.events = [event(inMinutes: 5)] } == .meeting(minutes: 5, colorHex: "#F59E0B"))
    }

    // MARK: - At rest

    @Test func atRestShowsNothingByDefault() {
        #expect(pick { _ in } == .rest(.nothing))
    }

    @Test func atRestCanShowTheNextEventToday() {
        let later = event(inMinutes: 90)
        #expect(pick { $0.rest = .nextEvent; $0.events = [later] } == .rest(.nextEvent(later.startDate)))
        #expect(pick { $0.rest = .nextEvent } == .rest(.nothing), "no event: nothing")
    }

    @Test func atRestCanShowPlanUsage() {
        #expect(pick { $0.rest = .planUsage; $0.fiveHour = limit(42) } == .rest(.planUsage(42)))
        #expect(pick { $0.rest = .planUsage } == .rest(.nothing), "no measurement yet: nothing")
    }

    // MARK: - Order

    /// What needs you beats everything.
    @Test func needsYouBeatsEverything() {
        let r = pick {
            $0.needsYou = needs(approvals: 1)
            $0.sessions = [session(.working, started: 60), session(.error)]
            $0.focusRunning = true
            $0.events = [event(inMinutes: 8)]
            $0.unseenFinished = true
            $0.fiveHour = limit(90)
        }
        #expect(r == .needsYou(count: 1, lit: false))
    }

    @Test func eachRungBeatsTheOnesBelowIt() {
        #expect(pick { $0.sessions = [session(.error), session(.working, started: 1)] } == .error)
        #expect(pick { $0.sessions = [session(.working, started: 1)]; $0.events = [event(inMinutes: 5)] }
                == .working(since: now.addingTimeInterval(-1), count: 1, phase: nil), "running before next")
        #expect(pick { $0.events = [event(inMinutes: 5)]; $0.unseenFinished = true } == .meeting(minutes: 5, colorHex: "#F59E0B"))
        #expect(pick { $0.unseenFinished = true; $0.fiveHour = limit(95) } == .done)
        #expect(pick { $0.fiveHour = limit(95); $0.parked = 2 } == .nearLimit(percent: 95))
        #expect(pick { $0.parked = 2; $0.rest = .planUsage; $0.fiveHour = limit(42) } == .parked(count: 2))
    }

    // MARK: - Parked windows

    @Test func parkedWindowsAreCountedWhenNothingElseApplies() {
        #expect(pick { $0.parked = 3 } == .parked(count: 3))
        #expect(pick { $0.parked = 0 } == .rest(.nothing))
        #expect(pick { $0.parked = 1; $0.unseenFinished = true } == .done)
        #expect(pick { $0.parked = 1; $0.sessions = [session(.working, started: 5)] }
                == .working(since: now.addingTimeInterval(-5), count: 1, phase: nil))
        #expect(pick { $0.parked = 1; $0.needsYou = needs(questions: 1) } == .needsYou(count: 1, lit: false))
    }

    /// The full order, top to bottom, each rung added in turn below the last.
    @Test func theWholeLadderInOrder() {
        var i = CompactRung.Inputs(now: now)
        i.rest = .planUsage
        i.fiveHour = limit(42)
        #expect(CompactRung.pick(i) == .rest(.planUsage(42)))
        i.parked = 2
        #expect(CompactRung.pick(i) == .parked(count: 2))
        i.fiveHour = limit(85)
        #expect(CompactRung.pick(i) == .nearLimit(percent: 85))
        i.unseenFinished = true
        #expect(CompactRung.pick(i) == .done)
        i.timebox = PlanNow(taskId: UUID(), title: "Notes", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600))
        #expect(CompactRung.pick(i) == .timebox(title: "Notes", minutesLeft: 10, progress: 0.5))
        i.events = [event(inMinutes: 4)]
        #expect(CompactRung.pick(i) == .meeting(minutes: 4, colorHex: "#F59E0B"))
        i.sessions = [session(.working, started: 10)]
        #expect(CompactRung.pick(i) == .working(since: now.addingTimeInterval(-10), count: 1, phase: nil))
        i.sessions.append(session(.ratelimit))
        #expect(CompactRung.pick(i) == .limited(resetsAt: now.addingTimeInterval(3600)))
        i.sessions.append(session(.error))
        #expect(CompactRung.pick(i) == .error)
        i.needsYou = needs(approvals: 1)
        #expect(CompactRung.pick(i) == .needsYou(count: 1, lit: false))
    }

    /// A click on the rung opens what it counts: the Inbox, Today on a meeting
    /// or a timebox, the parked windows. The others open Home.
    @Test func aRungOpensWhatItCounts() {
        #expect(CompactRung.needsYou(count: 2, lit: false).opens == .inbox)
        #expect(CompactRung.meeting(minutes: 5, colorHex: nil).opens == .plan)
        #expect(CompactRung.timebox(title: "x", minutesLeft: 3, progress: 0.2).opens == .plan)
        #expect(CompactRung.parked(count: 2).opens == .parked)
        #expect(CompactRung.done.opens == nil)
        #expect(CompactRung.rest(.nothing).opens == nil)
    }
}

/// What needs you, summed: held requests once each, the board's other items,
/// reviews, red checks and P0 messages.
@Suite
struct NeedsYouTests {

    @Test func theHeaderSaysHowMany() {
        #expect(NeedsYou().headerText == nil)
        #expect(NeedsYou(board: 1).headerText == "1 needs you")
        #expect(NeedsYou(approvals: 1, reviews: 2).headerText == "3 need you")
    }
}

/// The state the closed island reads: when a turn started, and whether a
/// finish happened while the island was closed.
@MainActor
@Suite(.serialized)
struct CompactRungStateTests {

    private func payload(_ event: String, session: String = "rung-session") -> [String: Any] {
        ["hook_event_name": event, "session_id": session, "cwd": "/Users/someone/Developer/demo",
         "term_program": "ghostty", "prompt": "do the thing"]
    }

    private var task: AgentTask? {
        let id = HookServer.taskId(forSession: "rung-session")
        return IslandState.shared.tasks.first { $0.id == id }
    }

    @Test func aPromptStartsTheTurnAndStopEndsIt() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        HookServer.shared.processEvent(name: "UserPromptSubmit", payload: payload("UserPromptSubmit"))
        #expect(task?.turnStartedAt != nil)
        HookServer.shared.processEvent(name: "Stop", payload: payload("Stop"))
        #expect(task?.turnStartedAt == nil)
    }

    @Test func aFailedTurnEndsToo() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        HookServer.shared.processEvent(name: "UserPromptSubmit", payload: payload("UserPromptSubmit"))
        HookServer.shared.processEvent(name: "StopFailure", payload: payload("StopFailure"))
        #expect(task?.turnStartedAt == nil)
    }

    @Test func openingTheIslandMarksTheFinishSeen() {
        let state = IslandState.shared, saved = state.mode
        defer { state.setMode(saved); state.unseenFinished = false }
        state.setMode(.compact)
        state.unseenFinished = true
        state.setMode(.expanded)
        #expect(state.unseenFinished == false)
    }

    @Test func aFinishWhileClosedIsRemembered() {
        let state = IslandState.shared, saved = state.mode
        defer { state.setMode(saved); state.unseenFinished = false }
        state.unseenFinished = false
        state.setMode(.compact)
        state.noteFinished()
        #expect(state.unseenFinished)
        state.unseenFinished = false
        state.setMode(.expanded)
        state.noteFinished()
        #expect(state.unseenFinished == false, "seen as it happened")
    }

    /// Nothing by default; tests never write the user's defaults.
    @Test func theRestItemDefaultsToNothing() {
        #expect(IslandRestItem.allCases == [.nothing, .nextEvent, .planUsage])
        #expect(CompactRung.Inputs().rest == .nothing)
    }
}

/// What the slot reads for each rung, and how the island's state feeds it.
@MainActor
@Suite(.serialized)
struct CompactNowSlotTests {

    @Test func eachRungReadsAsTheStudyShows() {
        let at = Calendar.current.date(bySettingHour: 16, minute: 40, second: 0, of: Date())!
        #expect(CompactNowSlot.label(for: .needsYou(count: 3, lit: false)) == "3")
        #expect(CompactNowSlot.label(for: .error) == "Error")
        #expect(CompactNowSlot.label(for: .limited(resetsAt: at)) == at.formatted(date: .omitted, time: .shortened))
        #expect(CompactNowSlot.label(for: .working(since: nil, count: 2, phase: nil)) == "2")
        #expect(CompactNowSlot.label(for: .working(since: nil, count: 1, phase: nil)) == nil, "one session: its timer")
        #expect(CompactNowSlot.workingPrefix(CompactRung.Phase(index: 3, total: 5)) == "3/5 · ")
        #expect(CompactNowSlot.workingPrefix(nil) == nil)
        #expect(CompactNowSlot.label(for: .meeting(minutes: 5, colorHex: nil)) == "5 m")
        #expect(CompactNowSlot.label(for: .meeting(minutes: 0, colorHex: nil)) == "Now")
        #expect(CompactNowSlot.label(for: .timebox(title: "x", minutesLeft: 48, progress: 0.47)) == "48 m")
        #expect(CompactNowSlot.label(for: .done) == "Done")
        #expect(CompactNowSlot.label(for: .nearLimit(percent: 84)) == "84%")
        #expect(CompactNowSlot.label(for: .rest(.planUsage(42))) == "42%")
        #expect(CompactNowSlot.label(for: .rest(.nextEvent(at))) == at.formatted(date: .omitted, time: .shortened))
        #expect(CompactNowSlot.label(for: .rest(.nothing)) == nil)
        #expect(CompactNowSlot.label(for: .parked(count: 3)) == "3")
    }

    /// Coloured by meaning: amber needs you, red once lit, working blue.
    @Test func eachRungTakesItsMeaningsColour() {
        #expect(CompactNowSlot.inkHex(for: .needsYou(count: 1, lit: false)) == NotchInk.textHex(BotState.approval.hex))
        #expect(CompactNowSlot.inkHex(for: .needsYou(count: 1, lit: true)) == NotchInk.textHex(BotState.error.hex))
        #expect(CompactNowSlot.inkHex(for: .working(since: nil, count: 2, phase: nil)) == NotchInk.textHex(BotState.working.hex))
        #expect(CompactNowSlot.inkHex(for: .meeting(minutes: 5, colorHex: "#3B82F6")) == NotchInk.textHex("#3B82F6"))
    }

    @Test func theIslandsStateFeedsTheRung() {
        let state = IslandState.shared
        let saved = (state.pendingApprovalCount, state.pendingQuestion, state.unseenFinished, state.rateLimits, state.restItem)
        defer {
            state.pendingApprovalCount = saved.0; state.pendingQuestion = saved.1; state.unseenFinished = saved.2
            state.rateLimits = saved.3; state.restItem = saved.4
        }
        // What needs you is the Inbox's queue, counted: two held approvals in it.
        let deck = InboxDeck.shared, source = deck.source
        defer { deck.source = source }
        deck.source = { now in
            var s = InboxQueue.Sources(now: now)
            s.approvals = [ApprovalInfo(sessionId: "a", tool: "Bash", command: "ls"), ApprovalInfo(sessionId: "b", tool: "Bash", command: "pwd")]
            return s
        }
        state.pendingQuestion = nil
        state.rateLimits = [RateLimitWindow(kind: "seven_day", percentUsed: 10, resetsAt: nil),
                            RateLimitWindow(kind: "five_hour", percentUsed: 81, resetsAt: nil)]
        state.restItem = .planUsage
        let i = state.compactRungInputs(focusRunning: true, parked: 2, now: Date())
        #expect(i.parked == 2)
        #expect(i.needsYou.approvals == 2 && i.needsYou.questions == 0)
        #expect(i.focusRunning)
        #expect(i.fiveHour?.percentUsed == 81, "the 5-hour window, not the weekly one")
        #expect(i.rest == .planUsage)
    }
}
