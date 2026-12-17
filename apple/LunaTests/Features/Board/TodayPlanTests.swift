import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign

/// The Luna UI Study's Today page: the week strip, Not planned by stage,
/// the day's rows and the band's lines.
struct TodayPlanTests {
    /// Thursday 30 October 2026.
    let today = "2026-10-30"

    private func task(_ n: Int, _ column: String = BoardStage.intake.rawValue) -> BoardTask {
        BoardTask(number: n, title: "Task \(n)", columnId: column, order: Double(n))
    }

    @Test func theWeekStartsOnMondayAndKnowsItsWeekend() {
        #expect(TodayPlan.week(of: today) == ["2026-10-26", "2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01"])
        #expect(TodayPlan.week(of: "2026-10-26").first == "2026-10-26", "a Monday is its own week's first day")
        #expect(TodayPlan.week(of: "2026-11-01").first == "2026-10-26", "a Sunday is its week's last")
        #expect(TodayPlan.isWeekend("2026-10-31") && TodayPlan.isWeekend("2026-11-01") && !TodayPlan.isWeekend(today))
        #expect(TodayPlan.weekday(today, today: today) == "Today")
        #expect(TodayPlan.dayNumber(today) == "30")
    }

    @Test func theBandNamesTheDayAndWhatIsOnIt() {
        let d = BoardLogic.date(ofDay: today)!
        #expect(TodayPlan.title(day: today, today: today) == "Today · \(d.formatted(.dateTime.weekday(.wide))) 30 \(d.formatted(.dateTime.month(.wide)))")
        #expect(!TodayPlan.title(day: "2026-10-31", today: today).hasPrefix("Today"))
        let c = BoardLogic.Capacity(planned: 285, limit: 360)
        #expect(TodayPlan.summary(planned: 5, capacity: c, meetings: 3) == "5 planned · 4h 45m of 6h · 3 meetings")
        #expect(TodayPlan.summary(planned: 0, capacity: .init(planned: 0, limit: 0), meetings: 1) == "0 planned · 1 meeting")
        #expect(TodayPlan.free(c) == "1h 15m free")
        #expect(TodayPlan.free(.init(planned: 405, limit: 360)) == "45m over")
        #expect(TodayPlan.free(.init(planned: 60, limit: 0)) == nil, "no workday, no free time to say")
    }

    @Test func notPlannedIsGroupedByStageReadyFirst() {
        var b = Board()
        var planned = task(1, BoardStage.plan.rawValue); planned.day = today
        var done = task(2, BoardStage.done.rawValue); done.completedAt = Date()
        b.tasks = [task(3, BoardStage.intake.rawValue), task(4, BoardStage.triage.rawValue), task(5, BoardStage.plan.rawValue), planned, done, task(6, BoardStage.verify.rawValue)]
        let sections = TodayPlan.sections(b)
        #expect(sections.map(\.title) == ["Plan", "Triage", "Intake", "Verify"])
        #expect(sections.map { $0.tasks.map(\.number) } == [[5], [4], [3], [6]])
    }

    @Test func theDaysRowsAreNowLaterEarlierAndNoTime() {
        func on(_ t: BoardTask) -> BoardTask { var t = t; t.day = today; return t }
        var standup = task(1); standup.startMinute = 9 * 60; standup.estimateMinutes = 30
        var now = task(2); now.startMinute = 10 * 60; now.estimateMinutes = 90
        var later = task(3); later.startMinute = 14 * 60; later.estimateMinutes = 60
        let loose = task(4)
        var done = task(5); done.startMinute = 16 * 60; done.completedAt = Date()
        (standup, now, later, done) = (on(standup), on(now), on(later), on(done))
        let looseOn = on(loose)
        let all = [later, looseOn, now, standup, done]
        let rows = TodayPlan.rows(all, day: today, isToday: true, nowMinute: 10 * 60 + 30)
        #expect(rows.now.map(\.number) == [2])
        #expect(rows.later.map(\.number) == [3])
        #expect(rows.earlier.map(\.number) == [1, 5], "past blocks, and done ones")
        #expect(rows.untimed.map(\.number) == [4])
        let another = TodayPlan.rows(all, day: today, isToday: false, nowMinute: 10 * 60 + 30)
        #expect(another.now.isEmpty && another.later.map(\.number) == [1, 2, 3, 5], "another day has no now")
        let working = TodayPlan.rows([looseOn, later], day: today, isToday: true, nowMinute: 8 * 60, running: [loose.id])
        #expect(working.now.map(\.number) == [4] && working.untimed.isEmpty, "an agent at work is now, even with no time")
        #expect(TodayPlan.timeRange(now) == "10:00 – 11:30" && TodayPlan.timeRange(loose) == nil)
    }

    @Test func aCardCarriedFromAnEarlierDayHasNoTimeTodayAndDoneOnesAreEarlier() {
        var carried = task(1); carried.day = "2026-10-29"; carried.startMinute = 15 * 60
        var finished = task(2); finished.day = today; finished.completedAt = Date()
        let rows = TodayPlan.rows([carried, finished], day: today, isToday: true, nowMinute: 10 * 60)
        #expect(rows.later.isEmpty && rows.untimed.map(\.number) == [1], "its old time is no time today")
        #expect(rows.earlier.map(\.number) == [2], "done with no time: earlier, not later")
        #expect(TodayPlan.timeRange(carried, on: today) == nil && TodayPlan.timeRange(carried, on: "2026-10-29") == "15:00 – 15:30")
        #expect(!TodayPlan.isTimed(carried, on: today) && TodayPlan.isTimed(carried, on: "2026-10-29"))
    }

    @Test func theWeekIsGroupedInOnePassAsEachDayWouldBe() {
        var b = Board()
        var monday = task(1); monday.day = "2026-10-26"
        var open = task(2); open.day = "2026-10-27"
        var done = task(3); done.day = "2026-10-27"; done.completedAt = Date()
        var thursday = task(4); thursday.day = today
        var old = task(5); old.day = "2026-09-01"
        b.tasks = [monday, open, done, thursday, old]
        let week = TodayPlan.week(of: today)
        let byDay = TodayPlan.byDay(week, board: b, today: today)
        for d in week {
            #expect(byDay[d]?.map(\.number) == BoardLogic.tasks(onDay: d, of: b, today: today).map(\.number), "\(d)")
        }
        #expect(Set(byDay[today]?.map(\.number) ?? []) == [1, 2, 4, 5], "today carries what is left open")
    }

    @Test func nowIsReadFromOneClockReading() {
        let d = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 10, minute: 59))!
        #expect(TodayPlan.minute(of: d) == 10 * 60 + 59)
    }

    @Test func theCapacityBarHasAPiecePerEstimatedCard() {
        var b = Board()
        b.labels = [BoardLabel(name: "Personal", excludedFromCapacity: true)]
        var a = task(1); a.estimateMinutes = 90
        var p = task(2); p.estimateMinutes = 30; p.labels = ["personal"]
        var d = task(3); d.estimateMinutes = 60; d.completedAt = Date()
        #expect(TodayPlan.segments([a, p, d, task(4)], board: b) == [90], "not Personal, not done, not unestimated")
    }

    @Test func aNotPlannedCardSaysWhatHelpsYouChoose() {
        var b = Board()
        b.labels = [BoardLabel(name: "hooks", hue: 2)]
        b.settings.dueDates = true
        let now = Date()
        var t = task(1, BoardStage.triage.rawValue)
        t.dueAt = now.addingTimeInterval(-2 * 86400)
        t.pullRequest = BoardPullRequest(number: 1, url: URL(string: "https://g/p/1")!, state: .open, checks: .failing, additions: 0, deletions: 0)
        t.acceptance = [BoardCheck(text: "a"), BoardCheck(text: "b")]
        t.labels = ["hooks", "notch"]
        let chips = TodayView<EmptyView>.chips(t, board: b, now: now)
        #expect(chips.map(\.text) == ["Overdue", "Checks failing", "2 criteria", "hooks"], "four at most, the pressing first")
        #expect(chips[0].tone == .bad && chips[1].tone == .bad && chips[3].hue == 2)
        #expect(TodayView<EmptyView>.chips(task(2), board: b, now: now).isEmpty)
    }

    @Test func aDropSaysWhereItWillLandAndHowLong() {
        #expect(TimeboxRail.previewLabel(start: 14 * 60 + 15, minutes: 45) == "14:15 – 15:00 · 45m")
        #expect(TimeboxRail.previewLabel(start: 23 * 60 + 30, minutes: 60) == "23:30 – 00:30 · 1h")
        #expect(BoardLogic.blockMinutes(90) == 90, "its estimate")
        #expect(BoardLogic.blockMinutes(nil) == 30, "else half an hour")
        #expect(BoardLogic.blockMinutes(5) == 15, "never thinner than a quarter hour")
        #expect(BoardLogic.blockMinutes(20, snap: 30) == 30, "nor than the board's grid")
        var t = task(1); t.day = today; t.startMinute = 600; t.estimateMinutes = 5
        #expect(TodayPlan.timeRange(t, snap: 30) == "10:00 – 10:30", "the list and the timeline agree on its length")
        let latest = TimeboxRail.dropStart(atY: TimeboxRail.y(ofMinute: 23 * 60 + 45, dayStart: 0), dayStart: 0, snap: 15, minutes: 60)
        #expect(latest == 23 * 60, "a drop near midnight is held back so it ends by midnight")
        #expect(TimeboxRail.dropStart(atY: TimeboxRail.y(ofMinute: 600, dayStart: 0), dayStart: 0, snap: 15, minutes: 60) == 600)
    }
}
