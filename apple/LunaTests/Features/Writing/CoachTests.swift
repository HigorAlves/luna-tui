import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The coach counts kinds of fixes, offers its recap once a week, and checks a
/// drill's answer the way a reader would: case and punctuation don't matter.
struct CoachTests {
    let calendar: Calendar = {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let now = ISO8601DateFormatter().date(from: "2026-10-19T09:00:00Z")!   // a Monday

    @Test func topThreeRulesOfTheLastSevenDays() {
        let taken = [PatternTally.Taken(rule: "since or for", day: "2026-10-17", count: 7),
                     PatternTally.Taken(rule: "missing the", day: "2026-10-16", count: 5),
                     PatternTally.Taken(rule: "run-on", day: "2026-10-15", count: 4),
                     PatternTally.Taken(rule: "spelling", day: "2026-10-01", count: 30),
                     PatternTally.Taken(rule: "comma splice", day: "2026-10-18", count: 2),
                     PatternTally.Taken(rule: "since or for", day: "2026-10-18", count: 1)]
        let activity = [PatternTally.Activity(day: "2026-10-18", fixes: 9, rewrites: 2, seconds: 600),
                        PatternTally.Activity(day: "2026-10-02", fixes: 50, rewrites: 9, seconds: 900)]
        let w = PatternTally.week(taken: taken, activity: activity, muted: ["run-on"], now: now, calendar: calendar)
        #expect(w.top.map(\.rule) == ["since or for", "missing the", "comma splice"])
        #expect(w.top.first?.count == 8)
        #expect(w.fixesTaken == 19)   // muting a rule hides it from the top three, not from the count
        #expect(w.rewrites == 2)
        #expect(w.secondsTalked == 600)
    }

    @Test func tiesGoToTheLatest() {
        let taken = [PatternTally.Taken(rule: "a", day: "2026-10-14", count: 3),
                     PatternTally.Taken(rule: "b", day: "2026-10-18", count: 3)]
        #expect(PatternTally.week(taken: taken, activity: [], muted: [], now: now, calendar: calendar).top.map(\.rule) == ["b", "a"])
    }

    @Test func theRecapComesOncePerWeek() {
        #expect(RecapSchedule.isDue(now: now, lastShown: nil, fixesThisWeek: 5, calendar: calendar))
        #expect(!RecapSchedule.isDue(now: now, lastShown: now.addingTimeInterval(-3600), fixesThisWeek: 5, calendar: calendar))
        // Last shown on the Sunday before: a new week.
        #expect(RecapSchedule.isDue(now: now, lastShown: now.addingTimeInterval(-86_400), fixesThisWeek: 5, calendar: calendar))
        #expect(!RecapSchedule.isDue(now: now, lastShown: nil, fixesThisWeek: 2, calendar: calendar))
    }

    @Test func drillAnswers() {
        #expect(DrillCheck.matches(answer: "I've worked here for two years.", typed: "i've worked here for two years"))
        #expect(DrillCheck.matches(answer: "Ela já está aqui.", typed: "ela ja esta aqui"))
        #expect(!DrillCheck.matches(answer: "I've worked here for two years.", typed: "I've worked here since two years"))
    }

    @Test func theHeadlineSaysWhatWasDone() {
        let week = PatternTally.WeekSummary(top: [], fixesTaken: 64, rewrites: 2, secondsTalked: 1320)
        #expect(CoachIslandView.headline(week) == "Your writing week · 64 fixes taken · 22 min talked")
        #expect(CoachIslandView.headline(PatternTally.WeekSummary(top: [], fixesTaken: 1, rewrites: 0, secondsTalked: 0))
                == "Your writing week · 1 fix taken")
    }
}
