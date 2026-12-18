import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Today tab's rows, the rung for a timebox, the plan's one timer.
struct TodayAgendaTests {
    /// One fixed calendar and zone, so no host setting decides a day or an hour.
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let today = "2026-10-21"
    var now: Date { Self.calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 14, minute: 20))! }
    private func at(_ h: Int, _ m: Int = 0) -> Date { Self.calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: h, minute: m))! }

    private func board() -> Board {
        var b = Board()
        func t(_ title: String, start: Int?, minutes: Int?) -> BoardTask {
            var t = BoardTask(number: 0, title: title, columnId: BoardStage.plan.rawValue, order: 1)
            t.day = today; t.startMinute = start; t.estimateMinutes = minutes
            return t
        }
        b.tasks = [t("Release notes", start: 14 * 60, minutes: 45), t("Review PR #25", start: 15 * 60, minutes: 30),
                   t("Answer the accountant", start: nil, minutes: 20), t("Plan spec", start: 10 * 60, minutes: 90)]
        b.tasks[3].completedAt = at(11, 40); b.tasks[3].actualSeconds = 102 * 60
        return b
    }

    @Test func nowComesFirstThenWhatIsTimedThenTheRest() {
        let events = [CalendarEventItem(id: "e1", title: "Design sync", startDate: at(16), endDate: at(16, 30), isAllDay: false, colorHex: nil),
                      CalendarEventItem(id: "e0", title: "Standup", startDate: at(9, 30), endDate: at(9, 45), isAllDay: false, colorHex: nil)]
        let items = TodayAgenda.items(board: board(), today: today, events: events, now: now, calendar: Self.calendar)
        #expect(items.map(\.title) == ["Release notes", "Review PR #25", "Design sync", "Answer the accountant"])
        #expect(items[0].when == .now && items[3].when == .anytime && items[2].kind == .event, "a past event and a done task drop off")
    }

    @Test func theSummaryCountsWhatIsLeftAndWhatWasDone() {
        let s = TodayAgenda.summary(board: board(), today: today, calendar: Self.calendar)
        #expect(s.left == 3 && s.minutesLeft == 95 && s.doneMinutes == 102 && s.limit == 360)
    }

    @Test func theBlockUnderWayIsTheTimeboxHoldingNow() {
        let current = TodayAgenda.current(board: board(), today: today, now: now, calendar: Self.calendar)
        #expect(current?.title == "Release notes" && current?.end == at(14, 45))
        #expect(TodayAgenda.current(board: board(), today: today, now: at(14, 50), calendar: Self.calendar) == nil)
    }

    @Test func theRungShowsTheTimeboxBelowMeetings() {
        let block = PlanNow(taskId: UUID(), title: "Release notes", start: at(14), end: at(14, 45))
        guard case .timebox(let title, let left, let progress)? = Optional(CompactRung.pick(.init(timebox: block, now: now))) else {
            Issue.record("no timebox rung"); return
        }
        #expect(title == "Release notes")
        #expect(left == Int((at(14, 45).timeIntervalSince(now) / 60).rounded(.up)))
        #expect(progress > 0 && progress < 1)
        #expect(CompactRung.pick(.init(focusRunning: true, timebox: block, now: now)) == CompactRung.pick(.init(timebox: block, now: now)),
                "focus keeps its bubble: the rung still shows the block")
        #expect(CompactRung.pick(.init(timebox: block, now: at(15))) == .rest(.nothing), "a block that ended shows nothing")
        #expect(CompactRung.timebox(title: "x", minutesLeft: 5, progress: 0.5).opens == .plan, "a click opens today's plan")
    }

    @Test func thePlansTimerFiresAtItsNextBoundaryOnly() {
        var b = board()
        b.settings.planningAt = 9 * 60
        b.settings.shutdownAt = 18 * 60
        let next = PlanClock.boundaries(board: b, today: today, now: now, calendar: Self.calendar)
        #expect(next.first?.kind == .timeboxEnds(b.tasks[0].id) && next.first?.at == at(14, 45))
        #expect(next.contains { $0.kind == .timeboxStarts(b.tasks[1].id) && $0.at == at(15) })
        #expect(next.last?.kind == .shutdown, "the shutdown hour, last today")
        #expect(!next.contains { $0.kind == .planning }, "the morning's has passed")
        b.settings.rituals = false
        #expect(!PlanClock.boundaries(board: b, today: today, now: now, calendar: Self.calendar).contains { $0.kind == .shutdown })
    }

    @Test func aBoundarySaysWhatItBrings() {
        let b = board()
        let start = PlanClock.Boundary(at: at(15), kind: .timeboxStarts(b.tasks[1].id))
        let n = PlanClock.nudge(for: start, board: b, now: at(15), calendar: Self.calendar)
        #expect(n?.text == "Time for Review PR #25." && n?.kind == .timebox && n?.taskId == b.tasks[1].id)
        #expect(n?.detail?.contains("Release notes is still open") == true, "the block before ran over")
        #expect(PlanClock.nudge(for: .init(at: at(14, 45), kind: .timeboxEnds(b.tasks[0].id)), board: b, now: now, calendar: Self.calendar) == nil)
        #expect(PlanClock.nudge(for: .init(at: at(18), kind: .shutdown), board: b, now: now, calendar: Self.calendar)?.kind == .shutdown)
    }

    @Test func theRitualsReviewADay() {
        let r = Rituals.review(board(), day: today, calendar: Self.calendar)
        #expect(r.done.map(\.title) == ["Plan spec"] && r.actualMinutes == 102)
        #expect(Set(r.missed.map(\.title)) == ["Release notes", "Review PR #25", "Answer the accountant"])
        var b = board()
        for i in b.tasks.indices { b.tasks[i].estimateMinutes = 200 }
        #expect(Rituals.overloaded(b, today: today).first?.day == today)
    }
}
