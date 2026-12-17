import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Today tab as NotchToday draws it: the headline (a meeting soon, the
/// block under way, what's next, the day done), the time-led rows and their
/// one action, the strip, and Join.
@MainActor
struct TodayHeadlineTests {
    /// One fixed calendar and zone, so no host setting decides a day or an hour.
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let today = "2026-10-30"
    private func at(_ h: Int, _ m: Int = 0, day: Int = 30) -> Date {
        Self.calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m))!
    }

    private func task(_ title: String, start: Int?, minutes: Int?, day: String? = nil) -> BoardTask {
        var t = BoardTask(number: 0, title: title, columnId: BoardStage.plan.rawValue, order: 1)
        t.day = day ?? today; t.startMinute = start; t.estimateMinutes = minutes
        return t
    }

    private func board() -> Board {
        var b = Board()
        b.tasks = [task("Session window redesign", start: 10 * 60, minutes: 90), task("Review PR #27", start: 13 * 60, minutes: 60),
                   task("Usage: realpath fix", start: nil, minutes: 30)]
        return b
    }

    private func event(_ title: String, _ start: Date, minutes: Double = 30, link: Bool = true) -> CalendarEventItem {
        CalendarEventItem(id: title, title: title, startDate: start, endDate: start.addingTimeInterval(minutes * 60), isAllDay: false,
                          colorHex: "#3B82F6", joinURL: link ? URL(string: "https://meet.google.com/abc-defg-hij") : nil, calendarName: "Work")
    }

    private func headline(_ b: Board, events: [CalendarEventItem] = [], now: Date, focused: Int = 0) -> TodayAgenda.Headline {
        let items = TodayAgenda.items(board: b, today: today, events: events, now: now, calendar: Self.calendar)
        return TodayAgenda.headline(items: items, board: b, today: today, events: events, focusedMinutes: focused, now: now, calendar: Self.calendar)
    }

    @Test func theBlockUnderWayLeadsWithTheTimeLeft() {
        guard case .now(let block) = headline(board(), now: at(10, 42)) else { Issue.record("no block"); return }
        #expect(block.item.title == "Session window redesign")
        #expect(block.minutesLeft(at: at(10, 42)) == 48, "48 m left")
        #expect(abs(block.progress(at: at(10, 42)) - 42.0 / 90) < 0.001)
    }

    @Test func aMeetingInsideTenMinutesTakesTheHeadline() {
        let standup = event("Standup", at(11, 30))
        guard case .meeting(let m) = headline(board(), events: [standup], now: at(11, 25)) else { Issue.record("no meeting"); return }
        #expect(m.event.id == "Standup" && m.minutes == 5, "in 5 m")
        guard case .now = headline(board(), events: [standup], now: at(11, 19)) else { Issue.record("eleven minutes out is not soon"); return }
        guard case .meeting(let begun) = headline(board(), events: [standup], now: at(11, 33)) else { Issue.record("begun"); return }
        #expect(begun.minutes == 0, "begun within ten minutes, still Join")
    }

    @Test func theMeetingRungsClickLandsOnThatMeeting() {
        let standup = event("Standup", at(11, 30))
        let rung = CompactRung.pick(.init(events: [standup], now: at(11, 25)))
        #expect(rung == .meeting(minutes: 5, colorHex: "#3B82F6"))
        #expect(IslandWindowController.clickOpens(rung, onRightEar: true, home: .overview) == .plan)
        guard case .meeting(let m) = headline(Board(), events: [standup], now: at(11, 25)) else { Issue.record("Today has no meeting"); return }
        #expect(m.minutes == 5 && m.event.joinURL != nil, "the same minutes, Join first")
    }

    /// The rung and Today's headline pick the same block under way: the
    /// timebox begun last, as `PlanClock` hands the rung (`TodayAgenda.current`),
    /// over an event under way and over an earlier timebox.
    @Test func theTimeboxRungsClickLandsOnTheBlockItShowed() {
        var b = Board()
        b.tasks = [task("Long block", start: 9 * 60, minutes: 120), task("Short block", start: 10 * 60, minutes: 30)]
        let offsite = event("Offsite", at(9, 30), minutes: 120)
        let now = at(10, 15)
        let rung = TodayAgenda.current(board: b, today: today, now: now, calendar: Self.calendar)
        #expect(rung?.title == "Short block")
        guard case .now(let block) = headline(b, events: [offsite], now: now) else { Issue.record("no block"); return }
        #expect(block.item.title == rung?.title, "the headline is the rung's block")
        guard case .now(let alone) = headline(Board(), events: [offsite], now: now) else { Issue.record("no event block"); return }
        #expect(alone.item.title == "Offsite", "with no timebox, the event under way")
    }

    /// Rollover off: what is left stays left open, and tomorrow's own first task is tomorrow's.
    @Test func withRolloverOffNothingRolls() {
        var b = board()
        b.settings.rollover = false
        b.tasks[0].completedAt = at(11, 40)
        b.tasks[1].completedAt = at(14)
        b.tasks.append(task("Planning notes", start: 9 * 60 + 30, minutes: 60, day: "2026-10-31"))
        guard case .dayDone(let d) = headline(b, now: at(18, 30)) else { Issue.record("not done"); return }
        #expect(d.rollsOver == 1 && !d.rolls, "one left open, and it does not roll")
        #expect(d.tomorrowTask?.title == "Planning notes" && d.tomorrowTask?.rolled == false)
        #expect(TodayAgenda.leftLabel(d) == "left open")
        b.settings.rollover = true
        guard case .dayDone(let on) = headline(b, now: at(18, 30)) else { Issue.record("not done"); return }
        #expect(on.rolls && TodayAgenda.leftLabel(on) == "rolls over" && on.tomorrowTask?.rolled == true)
    }

    /// Untimed rows keep the day's own order, as the user dragged it.
    @Test func untimedRowsKeepTheDaysOrder() {
        var b = Board()
        var first = task("Second on the board", start: nil, minutes: nil); first.number = 2; first.order = 2; first.dayOrder = 0
        var second = task("First on the board", start: nil, minutes: nil); second.number = 1; second.order = 1; second.dayOrder = 5
        b.tasks = [second, first]
        let items = TodayAgenda.items(board: b, today: today, events: [], now: at(9), calendar: Self.calendar)
        #expect(items.map(\.title) == ["Second on the board", "First on the board"])
        guard case .next(let next) = headline(b, now: at(9)) else { Issue.record("no next"); return }
        #expect(next.title == "Second on the board")
    }

    /// The strip holds everything it draws, focus and now included.
    @Test func theStripHoldsFocusAndNow() {
        let early = NotchMiniTimeline.Block(id: "f", kind: .focus, start: at(6, 30), end: at(7, 15))
        let s = TodayAgenda.strip(board: board(), today: today, events: [], extra: [early], now: at(10), calendar: Self.calendar)
        #expect(s.from == at(6, 30), "focus before the workday stretches it")
        let late = TodayAgenda.strip(board: board(), today: today, events: [], now: at(21, 10), calendar: Self.calendar)
        #expect(late.to >= at(21, 10), "after hours, now is still on the strip")
    }

    @Test func thenListsTheRestWithTheirOneAction() {
        var b = board()
        b.tasks[1].columnId = BoardStage.triage.rawValue
        b.tasks[1].acceptance = [BoardCheck(text: "It ships")]
        b.tasks[1].machine = BoardMachineFacts(ticketId: "t", state: "awaiting_approval", words: "waits", actions: [.init(id: "approve", allowed: true)])
        let events = [event("Standup", at(11, 30)), event("1:1 with design", at(16), link: false)]
        let now = at(11, 25)
        let items = TodayAgenda.items(board: b, today: today, events: events, now: now, calendar: Self.calendar)
        let h = TodayAgenda.headline(items: items, board: b, today: today, events: events, focusedMinutes: 0, now: now, calendar: Self.calendar)
        let rows = TodayAgenda.rest(items, after: h).map { TodayAgenda.row($0, now: now) }
        #expect(rows.map(\.title) == ["Session window redesign", "Review PR #27", "1:1 with design", "Usage: realpath fix"])
        #expect(rows[0].time == "now" && rows[0].mark == .now && rows[0].action == .done(b.tasks[0].id))
        #expect(rows[0].detail == "ends " + TodayAgenda.clock(at(11, 30)))
        #expect(rows[1].action == .approve(b.tasks[1].id) && rows[1].detail == "plan waits on you", "a plan waits: Approve")
        #expect(rows[2].action == .openInCalendar(events[1]), "no link: Open in Calendar")
        #expect(rows[3].time == "today" && rows[3].action == .focus(b.tasks[2].id, minutes: 30) && rows[3].detail == "30 m")
    }

    @Test func aMeetingSoonReadsItsCountdownAndLength() {
        let now = at(11, 18)
        let item = TodayAgenda.items(board: Board(), today: today, events: [event("Standup", at(11, 30))], now: now, calendar: Self.calendar)[0]
        let row = TodayAgenda.row(item, now: now)
        #expect(row.detail == "in 12 m · 30 m" && row.mark == .event(hex: "#3B82F6"))
        #expect(row.action == .join(item.event!))
    }

    @Test func nothingUnderWayLeadsWithWhatsNext() {
        guard case .next(let item) = headline(board(), now: at(12)) else { Issue.record("no next"); return }
        #expect(item.title == "Review PR #27")
        guard case .next(let untimed) = headline(board(), now: at(15)) else { Issue.record("an untimed task is next before shutdown"); return }
        #expect(untimed.when == .anytime && untimed.title == "Session window redesign", "a block whose time passed stays a task for today")
    }

    @Test func pastShutdownTheDayIsDoneAndWhatIsLeftRollsOver() {
        var b = board()
        b.tasks[0].completedAt = at(11, 40)
        b.tasks[1].completedAt = at(14)
        b.tasks.append(task("Planning notes", start: 9 * 60 + 30, minutes: 60, day: "2026-10-31"))
        let planning = event("Planning", at(9, 30, day: 31), minutes: 60)
        guard case .dayDone(let d) = headline(b, events: [planning], now: at(18, 30), focused: 250) else { Issue.record("not done"); return }
        #expect(d.done == 2 && d.focusedMinutes == 250 && d.rollsOver == 1)
        #expect(d.tomorrowEvent?.title == "Planning")
        #expect(d.tomorrowTask == .init(title: "Usage: realpath fix", rolled: true, estimate: 30), "the one left rolls over, first")
        guard case .next = headline(b, events: [planning], now: at(17)) else { Issue.record("before shutdown it is still next"); return }
    }

    @Test func aDayWithNothingLeftIsDoneAndOneWithNothingAtAllIsUnplanned() {
        var b = board()
        for i in b.tasks.indices { b.tasks[i].completedAt = at(12) }
        b.tasks.append(task("Planning notes", start: 9 * 60 + 30, minutes: 60, day: "2026-10-31"))
        guard case .dayDone(let d) = headline(b, now: at(15)) else { Issue.record("not done"); return }
        #expect(d.done == 3 && d.rollsOver == 0)
        #expect(d.tomorrowTask?.title == "Planning notes" && d.tomorrowTask?.rolled == false && d.tomorrowTask?.at == at(9, 30, day: 31))
        #expect(headline(Board(), now: at(15)) == .nothingPlanned)
    }

    @Test func theStripHoldsTheWorkdayItsEventsAndTimeboxes() {
        let s = TodayAgenda.strip(board: board(), today: today, events: [event("Standup", at(11, 30)), event("Late", at(20))], now: at(10), calendar: Self.calendar)
        #expect(s.from == at(8) && s.to == at(20, 30), "the workday, stretched to hold the late event")
        #expect(s.blocks.map(\.kind) == [.task, .event(hex: "#3B82F6"), .task, .event(hex: "#3B82F6")])
    }

    @Test func joinPausesARunningFocusThenOpensTheLink() {
        let engine = PomodoroEngine(history: nil)
        engine.startFocus(minutes: 25)
        #expect(CalendarService.joinPausesFocus(engine))
        var opened: [URL] = []
        CalendarService.join(event("Standup", at(11, 30)), engine: engine) { opened.append($0) }
        #expect(!engine.isRunning && engine.focusInProgress, "paused, its minutes banked")
        #expect(opened == [URL(string: "https://meet.google.com/abc-defg-hij")!])
        engine.stop()
    }

    @Test func noLinkOpensTheEventInCalendarAndLeavesFocusRunning() {
        let engine = PomodoroEngine(history: nil)
        engine.startFocus(minutes: 25)
        var opened: [URL] = []
        CalendarService.join(event("1:1", at(16), link: false), engine: engine) { opened.append($0) }
        #expect(engine.isRunning)
        #expect(opened.first?.scheme == "ical" && opened.first?.query == "method=show&options=more", "the event's own page in Calendar")
        engine.stop()
    }

    @Test func aLinkNamesItsHost() {
        #expect(CalendarService.provider(of: URL(string: "https://meet.google.com/x")!) == "Google Meet")
        #expect(CalendarService.provider(of: URL(string: "https://acme.zoom.us/j/1")!) == "Zoom")
        #expect(CalendarService.provider(of: URL(string: "https://teams.microsoft.com/l/x")!) == "Microsoft Teams")
        #expect(CalendarService.provider(of: URL(string: "https://example.com")!) == nil)
    }

    /// Outlook wraps links in Safe Links: the meeting inside is the link.
    /// Teams' new host and Zoom for Government are meetings too.
    @Test func meetingLinksAreFoundInsideSafeLinksAndOnNewHosts() {
        let wrapped = "https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fl%2Fmeetup-join%2F19%253ameeting_abc&data=05%7C01&reserved=0"
        let fromNotes = CalendarService.joinLink(url: nil, location: nil, notes: "Join: \(wrapped)")
        #expect(fromNotes?.host == "teams.microsoft.com" && fromNotes.flatMap(CalendarService.provider(of:)) == "Microsoft Teams")
        let fromURL = CalendarService.joinLink(url: URL(string: wrapped), location: nil, notes: nil)
        #expect(fromURL?.host == "teams.microsoft.com", "the event's own URL unwrapped too")
        #expect(CalendarService.joinLink(url: URL(string: "https://teams.cloud.microsoft/meet/123"), location: nil, notes: nil) != nil)
        let gov = CalendarService.joinLink(url: nil, location: "https://agency.zoomgov.com/j/123", notes: nil)
        #expect(gov != nil && gov.flatMap(CalendarService.provider(of:)) == "Zoom")
        #expect(CalendarService.provider(of: URL(string: "https://teams.cloud.microsoft/meet/1")!) == "Microsoft Teams")
        let other = "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.com%2Fdoc&data=x"
        #expect(CalendarService.joinLink(url: nil, location: other, notes: nil) == nil, "an ordinary link unwrapped is still no meeting")
    }

    /// An event with no identifier of its own, or one that repeats (its
    /// identifier opens the whole series), opens Calendar itself.
    @Test func anEventCalendarCannotNameOpensCalendar() {
        var e = event("1:1", at(16), link: false)
        #expect(CalendarService.calendarURL(for: e)?.scheme == "ical")
        e.hasOwnPage = false
        #expect(CalendarService.calendarURL(for: e) == nil)
        #expect(!CalendarService.hasOwnPage(identifier: nil, repeats: false))
        #expect(!CalendarService.hasOwnPage(identifier: "ABC", repeats: true))
        #expect(CalendarService.hasOwnPage(identifier: "ABC", repeats: false))
    }

    @Test func aRunSaysItsAgentAndPhase() {
        var run = BoardRun(id: UUID(), agentSessionId: "s", kind: .claudeCode, startedAt: at(10))
        run.phaseIndex = 3; run.totalPhases = 5
        #expect(TodayAgenda.runnerLine(run: run, detail: nil) == "Claude Code · phase 3 of 5")
        #expect(TodayAgenda.runnerLine(run: nil, detail: "1 h · Ship") == "1 h · Ship")
    }

    @Test func theLeftCardKeepsTheBoardsShareOfTheIslandsWidth() {
        #expect(TodayNow.leadWidth(islandWidth: 820) == 320, "the board's 320 at 820")
        #expect(TodayNow.leadWidth(islandWidth: 780) < TodayNow.leadWidth(islandWidth: 820) && TodayNow.leadWidth(islandWidth: 780) > 0,
                "narrower, not dropped, at 780")
    }
}
