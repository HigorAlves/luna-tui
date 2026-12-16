import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Luna UI Study's Rituals: which ritual the hour offers, when Today
/// prompts, the buddy's question at each step, where a card moves on, and the
/// notch going quiet once the day is shut down.
struct RitualsTests {
    /// Thursday 30 October 2026.
    let today = "2026-10-30"

    private func task(_ n: Int, _ column: String = BoardStage.intake.rawValue) -> BoardTask {
        BoardTask(number: n, title: "Task \(n)", columnId: column, order: Double(n))
    }

    @Test func eachRitualHasItsSteps() {
        #expect(Rituals.steps(.planning) == ["Review yesterday", "Choose today", "Fit the week", "Timebox"])
        #expect(Rituals.steps(.shutdown) == ["What you did", "What's left", "Tomorrow"])
    }

    @Test func theBandOffersTheRitualThatFitsTheHourOnce() {
        var s = BoardSettings()
        s.shutdownAt = 18 * 60
        #expect(Rituals.offered(s, today: today, minute: 8 * 60) == .planning, "the morning, until noon")
        #expect(Rituals.offered(s, today: today, minute: 14 * 60) == nil, "nothing between")
        #expect(Rituals.offered(s, today: today, minute: 18 * 60 + 30) == .shutdown)
        s.plannedOn = today
        #expect(Rituals.offered(s, today: today, minute: 8 * 60) == nil, "planned today: not offered again")
        s.shutDownOn = today
        #expect(Rituals.offered(s, today: today, minute: 19 * 60) == nil)
        s.rituals = false; s.plannedOn = nil; s.shutDownOn = nil
        #expect(Rituals.offered(s, today: today, minute: 8 * 60) == nil, "rituals off")
    }

    @Test func todayPromptsFromTheRitualHourUntilItIsDoneOrPutOff() {
        var s = BoardSettings()
        s.planningAt = 9 * 60; s.shutdownAt = 18 * 60
        #expect(Rituals.prompt(s, today: today, minute: 8 * 60 + 59) == nil, "not before the planning hour")
        #expect(Rituals.prompt(s, today: today, minute: 9 * 60) == .planning)
        #expect(Rituals.prompt(s, today: today, minute: 12 * 60) == nil, "the morning's ends at noon")
        #expect(Rituals.prompt(s, today: today, minute: 18 * 60) == .shutdown)
        s.plannedOn = today; s.shutDownOn = today
        #expect(Rituals.prompt(s, today: today, minute: 10 * 60) == nil && Rituals.prompt(s, today: today, minute: 19 * 60) == nil)
        s.plannedOn = "2026-10-29"
        #expect(Rituals.prompt(s, today: today, minute: 10 * 60) == .planning, "yesterday's doesn't count")
    }

    @Test func aCardMovesOnToAWorkdayAndTheWeekIsTheNextSeven() {
        #expect(Rituals.nextWorkday(after: "2026-10-30") == "2026-11-02", "Friday's next is Monday")
        #expect(Rituals.nextWorkday(after: "2026-10-27") == "2026-10-28")
        #expect(Rituals.dayName(today, today: today) == "Today" && Rituals.dayName("2026-10-31", today: today) == "Tomorrow")
        #expect(Rituals.week(from: "2026-11-01").first == "2026-11-01" && Rituals.week(from: "2026-11-01").count == 7)
        var b = Board()
        b.settings.workdayMinutes = 60
        var a = task(1); a.day = "2026-11-02"; a.estimateMinutes = 90
        var c = task(2); c.day = today; c.estimateMinutes = 30
        b.tasks = [a, c]
        #expect(Rituals.overThisWeek(b, today: today)?.day == "2026-11-02", "Monday is over, today fits")
    }

    @Test func whatTheAgentsDidIsTheDaysRunsAndSpend() {
        let cal = Calendar.current
        let day = cal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 11))!
        var t = task(1)
        var r = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: day)
        r.spend = [BoardSpend(at: day, usd: 1.5), BoardSpend(at: day.addingTimeInterval(-86400), usd: 9)]
        t.runs = [r, BoardRun(id: UUID(), agentSessionId: nil, kind: .codex, startedAt: day.addingTimeInterval(-86400))]
        var b = Board(); b.tasks = [t]
        let a = Rituals.agents(b, day: today)
        #expect(a.runs == 1 && a.usd == 1.5)
    }

    @Test func startTheDayOffersTheFirstBlockNotOverYet() {
        var b = Board()
        var early = task(1); early.day = today; early.startMinute = 9 * 60; early.estimateMinutes = 30
        var next = task(2); next.day = today; next.startMinute = 11 * 60
        var later = task(3); later.day = today; later.startMinute = 14 * 60
        b.tasks = [later, early, next]
        #expect(Rituals.firstBlock(b, today: today, minute: 10 * 60)?.number == 2, "the 9:00 block is over")
        #expect(Rituals.firstBlock(b, today: today, minute: 8 * 60)?.number == 1)
        #expect(Rituals.firstBlock(b, today: today, minute: 20 * 60) == nil)
    }

    @Test func theBuddyAsksEachStepsQuestion() {
        var done = task(1); done.completedAt = Date(); done.actualSeconds = 90 * 60
        let review = Rituals.Review(done: [done], missed: [task(2), task(3)], actualMinutes: 90, byLabel: [])
        #expect(Rituals.reviewLine(review).question == "Good morning. Yesterday: 1 done, 1h 30m of work.")
        #expect(Rituals.reviewLine(review).detail.hasSuffix("2 weren't done."))
        #expect(Rituals.reviewLine(Rituals.Review(done: [], missed: [], actualMinutes: 0, byLabel: [])).question == "Good morning. Yesterday was quiet.")
        #expect(Rituals.chooseLine(limit: 360, meetings: 3, meetingMinutes: 105).detail == "Pick from Not planned. Your workday is 6h; 3 meetings take 1h 45m of it.")
        #expect(Rituals.fitLine(over: ("2026-10-31", 435, 360), today: today, limit: 360).question == "Tomorrow looks full. Can anything wait?")
        #expect(Rituals.fitLine(over: nil, today: today, limit: 360).question == "Your week fits.")
        #expect(Rituals.timeboxLine(untimed: 2).question == "2 have no time yet. Put them on the day?")
        #expect(Rituals.didLine(review).question == "Nice day. 1 done, 1h 30m of work.")
        #expect(Rituals.leftLine(left: 1, tomorrow: .init(planned: 220, limit: 360)).question == "One thing is left. Where does it go?")
        let tomorrow = Rituals.tomorrowLine(day: "2026-10-31", today: today, capacity: .init(planned: 220, limit: 360), meetings: 1, planningAt: 9 * 60)
        #expect(tomorrow.question == "Tomorrow: 3h 40m planned, one meeting." && tomorrow.detail.hasSuffix("quiet until 9:00."))
    }

    @Test func aDoneOrPutOffRitualIsNotSaidAgainAndShutdownQuietsThePlan() {
        let cal = Calendar.current
        let at = cal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 9))!
        var b = Board()
        var t = task(1); t.day = today; t.startMinute = 10 * 60
        b.tasks = [t]
        #expect(PlanClock.nudge(for: .init(at: at, kind: .planning), board: b, now: at)?.kind == .planning)
        b.settings.plannedOn = today
        #expect(PlanClock.nudge(for: .init(at: at, kind: .planning), board: b, now: at) == nil, "planned today")
        let ten = at.addingTimeInterval(3600)
        #expect(PlanClock.nudge(for: .init(at: ten, kind: .timeboxStarts(t.id)), board: b, now: ten)?.kind == .timebox)
        b.settings.shutDownOn = today
        #expect(PlanClock.nudge(for: .init(at: ten, kind: .timeboxStarts(t.id)), board: b, now: ten) == nil, "shut down: quiet")
        #expect(PlanClock.nudge(for: .init(at: ten, kind: .shutdown), board: b, now: ten) == nil)
    }

    @Test func settingsReadOldBoardsWithoutTheRitualDays() throws {
        let s = try JSONDecoder().decode(BoardSettings.self, from: Data("{}".utf8))
        #expect(s.plannedOn == nil && s.shutDownOn == nil)
    }
}

/// Moving on from a ritual: a card leaves its time, and a later day counts as rolled.
@MainActor
struct RitualsStoreTests {
    private func make() -> BoardStore {
        let lunaStore = try! LunaStore(mode: .local(.testHost), inMemory: true)
        return BoardStore(folders: ProjectFolders(defaults: nil), now: { Date() })
    }

    @Test func movingOnClearsTheTimeAndCountsARoll() {
        let store = make()
        let t = store.addTask(title: "Left", day: "2026-10-30", startMinute: 600)
        store.moveOn(t.id, to: "2026-10-31")
        #expect(store.task(t.id)?.day == "2026-10-31" && store.task(t.id)?.startMinute == nil && store.task(t.id)?.rolledCount == 1)
        store.moveOn(t.id, to: nil)
        #expect(store.task(t.id)?.day == nil && store.task(t.id)?.rolledCount == 1, "off its day is no roll")
        store.markPlanned(on: "2026-10-30"); store.markShutDown(on: "2026-10-30")
        #expect(store.board.settings.plannedOn == "2026-10-30" && store.board.settings.shutDownOn == "2026-10-30")
    }
}
