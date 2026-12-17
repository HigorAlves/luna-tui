import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Schedules (Labs: Session tools, GxAutomation pin 43): Settings → Sessions
/// → Schedules starts a run by itself only because you scheduled it: its
/// prompt, folder, engine, days and time, a new or the same session. Each
/// next firing is one of `PlanClock`'s boundaries (no timer of its own);
/// missed by an hour or more (the Mac asleep) it is skipped and said.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ScheduledRunsTests {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        return c
    }()

    /// Monday 2 November 2026, at the hour and minute given.
    private func monday(_ h: Int, _ m: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    private func weekdays(at h: Int = 9, created: Date? = nil) -> SessionSchedule {
        SessionSchedule(prompt: "Triage the overnight failures", folder: "/tmp/proj", engine: AgentKind.claudeCode.rawValue,
                        weekdays: SessionSchedule.weekdaysOnly, hour: h, minute: 0, created: created ?? monday(6))
    }

    @Test func theNextFiringIsTheNextChosenDayAtItsTime() {
        let s = weekdays()
        #expect(SessionSchedule.next(s, after: monday(8), calendar: calendar) == monday(9))
        // Friday at 10:00 → Monday at 09:00, skipping the weekend.
        let friday = calendar.date(byAdding: .day, value: 4, to: monday(10))!
        let next = SessionSchedule.next(s, after: friday, calendar: calendar)
        #expect(next == calendar.date(byAdding: .day, value: 7, to: monday(9)))
        var off = s
        off.on = false
        #expect(SessionSchedule.next(off, after: monday(8), calendar: calendar) == nil)
        #expect(SessionSchedule.summary(s) == "Weekdays at \(SessionSchedule.time(s)) · proj · Claude Code · a new session")
    }

    @Test func dueFiresWithinTheHourAndIsSkippedPastIt() {
        let s = weekdays()
        #expect(SessionSchedule.due(s, now: monday(8, 59), calendar: calendar) == nil)
        #expect(SessionSchedule.due(s, now: monday(9, 30), calendar: calendar) == monday(9))
        var fired = s
        fired.lastFired = monday(9)
        #expect(SessionSchedule.due(fired, now: monday(9, 30), calendar: calendar) == nil, "once a firing")
        #expect(ArmedSend.decide(ArmedSend(text: "", at: monday(9)), now: monday(10, 30)) == .skip)
    }

    @Test func aDueRunStartsThroughTheRunnerAndAMissedOneIsSkippedAndSaid() async {
        var started: [String] = []
        let runs = ScheduledRuns(defaults: nil, calendar: calendar, runner: { s in started.append(s.prompt); return UUID() })
        runs.save(weekdays())
        #expect(runs.nextFiring(after: monday(8), enabled: true) == monday(9))
        #expect(runs.nextFiring(after: monday(8), enabled: false) == nil, "off with the session tools")
        await runs.fireDue(now: monday(9, 0))
        #expect(started == ["Triage the overnight failures"])
        #expect(runs.all.first?.lastFired == monday(9))
        await runs.fireDue(now: monday(9, 5))
        #expect(started.count == 1, "one run a firing")

        let late = ScheduledRuns(defaults: nil, calendar: calendar, runner: { s in started.append(s.prompt); return UUID() })
        late.save(weekdays())
        await late.fireDue(now: monday(11))
        #expect(started.count == 1, "two hours late: not started")
        #expect(late.all.first?.lastSkipped == monday(9))
        #expect(SessionSchedule.skippedLine(late.all[0])?.contains("skipped") == true)
    }

    @Test func theSameSessionIsRemembered() async {
        let id = UUID()
        let runs = ScheduledRuns(defaults: nil, calendar: calendar, runner: { _ in id })
        var s = weekdays()
        s.sameSession = true
        runs.save(s)
        await runs.fireDue(now: monday(9))
        #expect(runs.all.first?.sessionId == id)
    }

    @Test func theyAreKeptPerMac() throws {
        let defaults = try #require(UserDefaults(suiteName: "ScheduledRunsTests-\(UUID().uuidString)"))
        let runs = ScheduledRuns(defaults: defaults, calendar: calendar, runner: { _ in nil })
        runs.save(weekdays())
        let again = ScheduledRuns(defaults: defaults, calendar: calendar, runner: { _ in nil })
        #expect(again.all.map(\.prompt) == ["Triage the overnight failures"])
        again.remove(again.all[0].id)
        #expect(ScheduledRuns(defaults: defaults, calendar: calendar, runner: { _ in nil }).all.isEmpty)
    }
}
