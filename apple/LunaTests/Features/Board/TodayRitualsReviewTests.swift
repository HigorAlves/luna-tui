import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Today and the rituals against the wall clock and the calendar: a day the
/// clocks change, a card carried from an earlier day, rollover before the
/// morning's review, one block length, the week's load, the held lines.
struct TodayRitualsReviewTests {
    /// Sunday 1 November 2026: New York's clocks go back an hour at 2:00.
    static let dstDay = "2026-11-01"
    static let newYork: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private func ny(_ h: Int, _ m: Int = 0, day: Int = 1) -> Date {
        Self.newYork.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    private func wall(_ d: Date?) -> (Int, Int)? {
        guard let d else { return nil }
        let c = Self.newYork.dateComponents([.hour, .minute], from: d)
        return (c.hour ?? -1, c.minute ?? -1)
    }

    private func task(_ n: Int, day: String?, start: Int? = nil, estimate: Int? = nil) -> BoardTask {
        var t = BoardTask(number: n, title: "Task \(n)", columnId: BoardStage.plan.rawValue, order: Double(n))
        t.day = day; t.startMinute = start; t.estimateMinutes = estimate
        return t
    }

    // MARK: - The wall clock

    @Test func aMinuteOfTheDayIsTheWallClocksOnADayTheClocksChange() {
        let ten = TodayPlan.date(minute: 10 * 60, of: ny(9), calendar: Self.newYork)
        #expect(wall(ten)! == (10, 0), "not midnight plus 600 minutes, which is 9:00 after the clocks go back")
        #expect(wall(TodayPlan.date(minute: 24 * 60 + 30, of: ny(9), calendar: Self.newYork))! == (0, 30))
    }

    @Test func theTimersBoundariesAndTheBlockUnderWayFollowTheWallClock() {
        var b = Board()
        b.settings.rituals = false
        let t = task(1, day: Self.dstDay, start: 10 * 60, estimate: 60)
        b.tasks = [t]
        let next = PlanClock.boundaries(board: b, today: Self.dstDay, now: ny(9), calendar: Self.newYork)
        #expect(next.first?.kind == .timeboxStarts(t.id) && wall(next.first?.at)! == (10, 0))
        #expect(next.contains { $0.kind == .timeboxEnds(t.id) && wall($0.at)! == (11, 0) })
        let now = TodayAgenda.current(board: b, today: Self.dstDay, now: ny(10, 30), calendar: Self.newYork)
        #expect(now?.taskId == t.id && wall(now?.start)! == (10, 0) && wall(now?.end)! == (11, 0))
        #expect(TodayAgenda.current(board: b, today: Self.dstDay, now: ny(9, 30), calendar: Self.newYork) == nil, "9:30 is before the block")
        let items = TodayAgenda.items(board: b, today: Self.dstDay, events: [], now: ny(9), calendar: Self.newYork)
        if case .at(let d) = items.first?.when { #expect(wall(d)! == (10, 0)) } else { Issue.record("a timed item") }
    }

    // MARK: - A card carried from an earlier day

    @Test func aCarriedCardsOldTimeIsNoTimeTodayAnywhere() {
        let today = "2026-10-30"
        let cal = Calendar.current
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: h, minute: m))! }
        var b = Board()
        b.settings.rituals = false
        let carried = task(1, day: "2026-10-29", start: 10 * 60, estimate: 60)
        b.tasks = [carried]
        let items = TodayAgenda.items(board: b, today: today, events: [], now: at(8))
        #expect(items.map(\.when) == [.anytime], "no 10:00 for yesterday's time")
        #expect(TodayAgenda.current(board: b, today: today, now: at(10, 15)) == nil)
        #expect(!PlanClock.boundaries(board: b, today: today, now: at(8)).contains { $0.kind == .timeboxStarts(carried.id) })
        let plan = DayPlanner.plan(board: b, today: today, events: [], now: at(8))
        #expect(plan.blocks.map(\.taskId) == [carried.id], "placed like any untimed card, not left out as busy")
    }

    // MARK: - One block length

    @Test func everyPlaceTakesTheTimelinesBlockLength() {
        let today = "2026-10-30"
        let cal = Calendar.current
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: h, minute: m))! }
        var b = Board()
        b.settings.rituals = false
        let short = task(1, day: today, start: 10 * 60, estimate: 10)
        b.tasks = [short]
        // A 10-minute estimate is a quarter-hour block on the timeline.
        #expect(PlanClock.boundaries(board: b, today: today, now: at(9)).contains { $0.kind == .timeboxEnds(short.id) && $0.at == at(10, 15) })
        #expect(TodayAgenda.current(board: b, today: today, now: at(10, 12))?.end == at(10, 15))
        let n = PlanClock.nudge(for: .init(at: at(10), kind: .timeboxStarts(short.id)), board: b, now: at(10))
        #expect(n?.until == at(10, 15))
        var loose = task(2, day: today, estimate: 10)
        loose.number = 2
        var c = Board(); c.tasks = [loose]; c.settings.snapMinutes = 5
        #expect(DayPlanner.plan(board: c, today: today, events: [], now: at(9)).blocks.first?.minutes == 15)
    }

    // MARK: - Review yesterday, after rollover

    @Test func aRollCountsForEveryDayItWasCarriedThroughAndNoOther() {
        var t = task(1, day: "2026-10-30")
        t.lastRoll = BoardRoll(from: "2026-10-27", onto: "2026-10-30")
        var b = Board(); b.tasks = [t]
        #expect(Rituals.review(b, day: "2026-10-29").missed.count == 1 && Rituals.review(b, day: "2026-10-27").missed.count == 1)
        #expect(Rituals.review(b, day: "2026-10-26").missed.isEmpty)
        b.tasks[0].day = nil
        #expect(Rituals.review(b, day: "2026-10-29").missed.count == 1, "sent back to Not planned, still undone that day")
    }

    // MARK: - The week

    @Test func fitTheWeekCountsTodaysCarriedCardsAsTheStripDoes() {
        let today = "2026-10-30"
        var b = Board()
        b.settings.workdayMinutes = 60
        b.tasks = [task(1, day: "2026-10-28", estimate: 90)]
        let strip = TodayPlan.byDay(Rituals.week(from: today), board: b, today: today)
        #expect(strip[today]?.count == 1)
        #expect(Rituals.overThisWeek(b, today: today)?.day == today && Rituals.overThisWeek(b, today: today)?.planned == 90)
    }

    // MARK: - The capacity bar

    @Test func planMyDaysBlocksAddOnlyWhatTheBarDoesNotHold() {
        let estimated = task(1, day: "2026-10-30", estimate: 45), loose = task(2, day: "2026-10-30")
        let blocks = [DayPlanner.Block(taskId: estimated.id, title: "", start: 600, minutes: 45),
                      DayPlanner.Block(taskId: loose.id, title: "", start: 660, minutes: 30)]
        #expect(TodayPlan.segments([estimated, loose], board: Board()) == [45])
        #expect(TodayPlan.proposed(blocks, tasks: [estimated, loose]) == [30], "the estimated card is counted once")
        #expect(TodayPlan.proposed(blocks, tasks: [estimated]).isEmpty, "a card filtered out adds nothing")
    }

    // MARK: - Noon

    @Test func noonIsABoundarySoPlanningGoesAway() {
        let cal = Calendar.current
        let ten = cal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 10))!
        let b = Board()
        let next = PlanClock.boundaries(board: b, today: "2026-10-30", now: ten)
        #expect(next.contains { $0.kind == .noon && TodayPlan.minute(of: $0.at) == Rituals.noon })
        #expect(PlanClock.nudge(for: .init(at: ten, kind: .noon), board: b, now: ten) == nil, "nothing is said: the band redraws")
    }

    // MARK: - Held lines

    @Test func aHeldLineIsDroppedOnceItNoLongerMatters() {
        let today = "2026-10-30"
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 11))!
        var b = Board()
        let t = task(1, day: today, start: 10 * 60, estimate: 30)
        b.tasks = [t]
        let planning = PlanNudge(kind: .planning, text: "", day: today)
        #expect(PlanSay.matters(planning, board: b, today: today, now: now))
        #expect(!PlanSay.matters(planning, board: b, today: "2026-10-31", now: now), "a day that has passed")
        let block = PlanNudge(kind: .timebox, text: "", taskId: t.id, day: today, until: now.addingTimeInterval(-60))
        #expect(!PlanSay.matters(block, board: b, today: today, now: now), "the block is over")
        b.settings.plannedOn = today
        #expect(!PlanSay.matters(planning, board: b, today: today, now: now), "planned meanwhile")
        b.settings.shutDownOn = today
        let due = PlanNudge(kind: .due, text: "", taskId: t.id, day: today)
        #expect(!PlanSay.matters(due, board: b, today: today, now: now), "shut down: the plan is quiet")
        #expect(PlanSay.matters(PlanNudge(kind: .budget, text: ""), board: b, today: today, now: now), "money is said after Shut down")
        b.settings.shutDownOn = nil
        b.tasks[0].completedAt = now
        #expect(!PlanSay.matters(due, board: b, today: today, now: now), "done meanwhile")
    }

    @Test func aNewerLineDoesNotPushOutOneThatMattersMore() {
        let today = "2026-10-30"
        let now = Date()
        var b = Board()
        let t = task(1, day: today)
        b.tasks = [t]
        let due = PlanNudge(kind: .due, text: "due", taskId: t.id, day: today)
        let planning = PlanNudge(kind: .planning, text: "plan", day: today)
        #expect(PlanSay.hold(planning, over: due, board: b, today: today, now: now).text == "due")
        #expect(PlanSay.hold(due, over: planning, board: b, today: today, now: now).text == "due")
        b.tasks[0].completedAt = now
        #expect(PlanSay.hold(planning, over: due, board: b, today: today, now: now).text == "plan", "a stale one gives way")
        #expect(PlanSay.hold(planning, over: nil, board: b, today: today, now: now).text == "plan")
    }
}

/// The window's way into a ritual or Today: a day stamped as it opens, steps
/// that start over on another day, a task's page put away.
@MainActor
struct BoardNavigatorRitualTests {
    @Test func aRitualKeepsTheDayItOpenedOnPastMidnight() {
        let nav = BoardNavigator()
        nav.open(.shutdown, today: "2026-10-30")
        #expect(nav.day(of: .shutdown, today: "2026-10-31") == "2026-10-30", "finished at 00:30, it is the evening's")
        nav.ritualStep[.shutdown] = 2
        nav.ritual = nil
        nav.open(.shutdown, today: "2026-10-30")
        #expect(nav.ritualStep[.shutdown] == 2, "the same day comes back to its step")
        nav.ritual = nil
        nav.open(.shutdown, today: "2026-10-31")
        #expect(nav.ritualStep[.shutdown] == nil && nav.day(of: .shutdown, today: "2026-10-31") == "2026-10-31", "another day starts over")
        #expect(nav.day(of: nil, today: "2026-11-01") == "2026-11-01")
    }

    @Test func theNotchsRitualAndTodayComeInFrontOfATasksPage() {
        let nav = BoardNavigator()
        nav.pageTask = UUID()
        let asks = nav.asks
        nav.start(.planning, today: "2026-10-30")
        #expect(nav.pageTask == nil && nav.ritual == .planning && nav.asks == asks + 1, "the window switches to the board")
        nav.ritual = nil
        nav.pageTask = UUID()
        nav.showToday()
        #expect(nav.pageTask == nil && nav.today)
    }
}

/// Moving a card on from a ritual, and planning it on a day.
@MainActor
struct RitualMovesTests {
    private func make() -> BoardStore {
        let luna = try! LunaStore(mode: .local(.testHost), inMemory: true)
        return BoardStore(folders: ProjectFolders(defaults: nil), now: { Date() })
    }

    @Test func movingOnToWhereACardAlreadyIsChangesNothing() {
        let store = make()
        let t = store.addTask(title: "Lit", day: "2026-10-30", startMinute: 600)
        let before = store.task(t.id)
        store.moveOn(t.id, to: "2026-10-30")
        #expect(store.task(t.id) == before, "its time stays")
    }

    @Test func movingOnLogsItGoesToTheEndOfTheDayAndPlanningKeepsTheRolls() {
        let store = make()
        let other = store.addTask(title: "Already there", day: "2026-10-31")
        let t = store.addTask(title: "Left", day: "2026-10-30", startMinute: 600)
        store.moveOn(t.id, to: "2026-10-31")
        let moved = store.task(t.id)!
        #expect(moved.activity.last?.what == "moved it on to 2026-10-31")
        #expect((moved.dayOrder ?? 0) > (store.task(other.id)?.dayOrder ?? 0))
        store.schedule(t.id, on: "2026-11-02")
        #expect(store.task(t.id)?.rolledCount == 1, "\"Rolled over\" is history: planning it elsewhere keeps it")
    }
}
