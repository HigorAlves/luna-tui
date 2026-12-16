import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The planner's decisions: days, which date column holds a card, a drop,
/// rollover, recurrences, capacity, a run's state, the due chip.
struct BoardPlannerTests {
    let today = "2026-10-21"   // a Wednesday
    private func task(_ title: String, _ column: String = BoardStage.intake.rawValue, day: String? = nil) -> BoardTask {
        var t = BoardTask(number: 0, title: title, columnId: column, order: 1)
        t.day = day
        return t
    }

    @Test func daysAreKeysThatAddUp() {
        let d = BoardLogic.date(ofDay: today)!
        #expect(BoardLogic.dayKey(d) == today)
        #expect(BoardLogic.day(today, plus: 1) == "2026-10-22" && BoardLogic.day(today, plus: 11) == "2026-11-01")
        #expect(BoardLogic.days(from: today, to: "2026-11-01") == 11 && BoardLogic.days(from: today, to: "2026-10-20") == -1)
        #expect(BoardLogic.weekday(of: today) == 4, "Wednesday")
        #expect(BoardLogic.date(ofDay: "nope") == nil)
    }

    @Test func aDayHoldsTheCardsPutOnItWhateverTheirColumn() {
        var b = Board()
        let a = task("a", BoardStage.plan.rawValue, day: today), q = task("q", BoardStage.evidence.rawValue, day: today)
        let late = task("late", BoardStage.build.rawValue, day: "2026-10-18")
        var lateDone = task("lateDone", BoardStage.done.rawValue, day: "2026-10-18"); lateDone.completedAt = Date()
        let tomorrow = task("tomorrow", BoardStage.plan.rawValue, day: "2026-10-22")
        b.tasks = [a, q, late, lateDone, tomorrow, task("none")]
        #expect(BoardLogic.tasks(onDay: today, of: b, today: today).map(\.title) == ["a", "q", "late"], "a late one still shows on today")
        #expect(BoardLogic.tasks(onDay: "2026-10-18", of: b, today: today).map(\.title) == ["late", "lateDone"])
        #expect(BoardLogic.tasks(onDay: "2026-10-22", of: b, today: today).map(\.title) == ["tomorrow"])
    }

    @Test func aCardShowsOnTheBoardByItsStatus() {
        #expect(BoardLogic.stage(of: task("a")) == .intake)
        #expect(BoardLogic.stage(of: task("b", BoardStage.build.rawValue, day: today)) == .build, "a day does not move it")
        #expect(BoardLogic.stage(of: task("c", "gone")) == .intake, "a column that went: Intake")
        var done = task("d", BoardStage.evidence.rawValue); done.completedAt = Date()
        #expect(BoardLogic.stage(of: done) == .done)
    }

    @Test func capacityLeavesOutLabelsThatDoNotFillTheDay() {
        var a = task("a"); a.estimateMinutes = 90
        var p = task("p"); p.estimateMinutes = 60; p.labels = ["Personal"]
        let labels = [BoardLabel(name: "personal", excludedFromCapacity: true)]
        #expect(BoardLogic.plannedMinutes([a, p]) == 150 && BoardLogic.plannedMinutes([a, p], labels: labels) == 90)
        var b = Board(); b.labels = labels
        let c = BoardLogic.capacity(of: [a, p], board: b)
        #expect(c.line == "1h 30m of 6h" && !c.over && c.fraction == 90.0 / 360, "Personal does not fill the workday")
        b.settings.workdayMinutes = 0
        #expect(BoardLogic.capacity(of: [a], board: b).line == "1h 30m", "no workday: just what is planned")
        #expect(BoardLogic.duration(minutes: 45) == "45m" && BoardLogic.duration(minutes: 120) == "2h" && BoardLogic.duration(minutes: 102) == "1h 42m")
    }

    @Test func aRunsStateIsTheSessionsOnTopOfTheHarness() {
        #expect(BoardLogic.runState(reported: .working, session: .approval) == .waitingOnYou)
        #expect(BoardLogic.runState(reported: .working, session: .question) == .waitingOnYou)
        #expect(BoardLogic.runState(reported: .waitingOnYou, session: .idle) == .waitingOnYou, "the harness said so")
        #expect(BoardLogic.runState(reported: .waitingOnYou, session: .working) == .waitingOnYou,
                "said mid-turn, it holds; the next turn starting clears it (RunController)")
        #expect(BoardLogic.runState(reported: .working, session: .failed("x")) == .failed)
        #expect(BoardLogic.runState(reported: .done, session: .ended) == .done)
        #expect(BoardLogic.runState(reported: .working, session: .ended) == .stopped)
        #expect(BoardLogic.runState(reported: nil, session: nil) == nil)
        #expect(BoardLogic.isWaitingOnYou(.blocked) && !BoardLogic.isWaitingOnYou(.working))
        #expect(!BoardLogic.isOpen(.done) && BoardLogic.isOpen(.waitingOnYou) && BoardLogic.isOpen(nil))
    }

    @Test func theDueChipShowsThreeDaysOut() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 10))!
        #expect(BoardLogic.dueChip(now.addingTimeInterval(3600), now: now)?.text == "Due today")
        #expect(BoardLogic.dueChip(now.addingTimeInterval(-86400 * 2), now: now)?.text == "Overdue")
        #expect(BoardLogic.dueChip(now.addingTimeInterval(86400), now: now)?.text == "Due tomorrow")
        #expect(BoardLogic.dueChip(now.addingTimeInterval(86400 * 2), now: now)?.text.hasPrefix("Due ") == true)
        #expect(BoardLogic.dueChip(now.addingTimeInterval(86400 * 9), now: now) == nil)
    }

    @Test func recurrenceRulesSayThemselves() {
        #expect(RecurrenceRule.everyNDays(3).label == "Every 3 days" && RecurrenceRule.weekdays.label == "Every weekday")
    }
}

/// "Plan my day": today's untimed tasks laid into the free time, never over
/// an event or a timebox, most pressing first; what does not fit is said.
struct DayPlannerTests {
    let today = "2026-10-21"
    private func at(_ h: Int, _ m: Int = 0) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: h, minute: m))! }

    @Test func gapsAreTheTimeBetweenBusySpans() {
        let g = DayPlanner.gaps(from: 840, to: 1140, busy: [(900, 930), (960, 990), (880, 905)])
        #expect(g.map(\.0) == [840, 930, 990] && g.map(\.1) == [880, 960, 1140])
    }

    @Test func tasksGoAroundTheCalendarAndWhatIsTimeboxed() {
        var b = Board()
        func t(_ title: String, _ estimate: Int?, start: Int? = nil, priority: BoardPriority = .none) -> BoardTask {
            var t = BoardTask(number: 0, title: title, columnId: BoardStage.plan.rawValue, priority: priority, order: Double(b.tasks.count))
            t.day = today; t.estimateMinutes = estimate; t.startMinute = start
            return t
        }
        b.tasks = [t("Review PR", 30, start: 15 * 60), t("Answer the accountant", 20), t("Ship it", 45, priority: .high), t("Huge", 600)]
        let events = [CalendarEventItem(id: "e", title: "Design sync", startDate: at(16), endDate: at(16, 30), isAllDay: false, colorHex: nil)]
        let p = DayPlanner.plan(board: b, today: today, events: events, now: at(14, 20))
        #expect(p.blocks.map(\.title) == ["Ship it", "Answer the accountant"], "priority first; the timeboxed one is not moved")
        #expect(p.blocks[0].start == 16 * 60 + 30 && p.blocks[0].minutes == 45, "the half hour before the timebox is too short for it")
        #expect(p.blocks[1].start == 14 * 60 + 30, "from the next grid line after now")
        #expect(p.blocks.allSatisfy { blk in !(blk.start < 15 * 60 + 30 && blk.start + blk.minutes > 15 * 60) }, "never over the timebox")
        #expect(p.blocks.allSatisfy { blk in !(blk.start < 16 * 60 + 30 && blk.start + blk.minutes > 16 * 60) }, "never over the event")
        #expect(p.leftOver == [b.tasks[3].id], "ten hours does not fit")
    }
}
