import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The streak is the part users will notice being wrong, and the rules are
/// fiddly: it must survive "I haven't worked yet today" without resetting, and
/// it must break on a real gap.
@Suite
struct FocusStoreTests {

    /// A fixed "today" so the suite does not change behaviour at midnight.
    private let today = FocusStore.dayString(from: Date(timeIntervalSince1970: 1_767_225_600))  // 2026-01-01

    private func day(_ offset: Int) -> String {
        let base = Date(timeIntervalSince1970: 1_767_225_600)
        return FocusStore.dayString(from: base.addingTimeInterval(Double(offset) * 86_400))
    }

    private func store(_ days: [(Int, Double)]) -> FocusStore {
        var s = FocusStore()
        for (offset, minutes) in days {
            s.days.append(FocusDay(date: day(offset), minutes: minutes, sessions: 1))
        }
        return s
    }

    // MARK: - Recording

    @Test func twoSessionsOnTheSameDaySum() {
        var s = FocusStore()
        s.record(minutes: 25, on: day(0))
        s.record(minutes: 25, on: day(0))
        #expect(s.days.count == 1)
        #expect(s.days[0].minutes == 50)
        #expect(s.days[0].sessions == 2)
    }

    @Test func sessionsOnDifferentDaysStaySeparateAndSorted() {
        var s = FocusStore()
        s.record(minutes: 10, on: day(-2))
        s.record(minutes: 20, on: day(0))
        s.record(minutes: 30, on: day(-1))
        #expect(s.days.map(\.date) == [day(-2), day(-1), day(0)], "kept in chronological order")
        #expect(s.days.map(\.minutes) == [10, 30, 20])
    }

    // MARK: - Streak

    @Test func aRunOfConsecutiveDaysEndingTodayIsTheStreak() {
        let s = store([(-2, 25), (-1, 25), (0, 25)])
        #expect(s.streak(asOf: day(0)) == 3)
    }

    @Test func notHavingStartedTodayDoesNotBreakTheStreak() {
        // Worked yesterday and the day before; today is still young.
        let s = store([(-2, 25), (-1, 25)])
        #expect(s.streak(asOf: day(0)) == 2,
                "a streak must survive until today actually ends")
    }

    @Test func aMissedDayBreaksTheStreak() {
        // Worked 4 and 3 days ago, nothing 2 days ago, then yesterday and today.
        let s = store([(-4, 25), (-3, 25), (-1, 25), (0, 25)])
        #expect(s.streak(asOf: day(0)) == 2, "only the run touching today counts")
    }

    @Test func anEmptyStoreHasNoStreak() {
        #expect(FocusStore().streak(asOf: day(0)) == 0)
    }

    @Test func aStaleStoreHasNoStreak() {
        // Last worked three days ago: the run no longer reaches today or yesterday.
        let s = store([(-4, 25), (-3, 25)])
        #expect(s.streak(asOf: day(0)) == 0)
    }

    @Test func aDayWithZeroMinutesDoesNotCountTowardTheStreak() {
        var s = store([(-1, 25)])
        s.days.append(FocusDay(date: day(0), minutes: 0, sessions: 0))
        #expect(s.streak(asOf: day(0)) == 1, "an empty day is not a worked day")
    }

    // MARK: - 7-day window

    @Test func theWindowIsAlwaysSevenEntriesOldestFirst() {
        let s = store([(-1, 25), (0, 50)])
        let week = s.lastSevenDays(asOf: day(0))
        #expect(week.count == 7)
        #expect(week.first?.date == day(-6))
        #expect(week.last?.date == day(0))
        #expect(week.last?.minutes == 50)
        #expect(week[5].minutes == 25)
    }

    @Test func daysWithNoSessionsAreZeroFilledNotOmitted() {
        let week = store([(0, 25)]).lastSevenDays(asOf: day(0))
        #expect(week.count == 7)
        #expect(week.dropLast().allSatisfy { $0.minutes == 0 })
    }

    @Test func historyOlderThanTheWindowIsExcludedButNotDeleted() {
        var s = store([(-30, 999), (0, 25)])
        let week = s.lastSevenDays(asOf: day(0))
        #expect(week.allSatisfy { $0.minutes != 999 })
        s.record(minutes: 5, on: day(0))
        #expect(s.days.contains { $0.minutes == 999 }, "old history is kept on disk")
    }

    // MARK: - Round-trip

    @Test func itRoundTripsThroughJSON() throws {
        let s = store([(-1, 25), (0, 50)])
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(FocusStore.self, from: data)
        #expect(back.days.map(\.date) == s.days.map(\.date))
        #expect(back.days.map(\.minutes) == s.days.map(\.minutes))
    }

    @Test func totalsAreDerivedNotStored() {
        let s = store([(-1, 25), (0, 50)])
        #expect(s.totalMinutes(in: s.lastSevenDays(asOf: day(0))) == 75)
    }
}
