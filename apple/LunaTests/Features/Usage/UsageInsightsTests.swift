import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What the Usage pane shows, computed from the daily history. Pinned on a
/// fixed calendar and "today" so the numbers do not move with the clock.
struct UsageInsightsTests {

    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2   // Monday
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    /// 2026-10-02 is a Friday.
    private var today: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 2))! }

    private func day(_ date: String, model: String = "claude-opus-5-5",
                     _ counts: TokenCounts, cost: [String: Double], hours: [Int: Int] = [:]) -> UsageDay {
        var byHour = Array(repeating: 0, count: 24)
        for (h, n) in hours { byHour[h] = n }
        return UsageDay(date: date, byModel: [model: counts], costByProject: cost, responsesByHour: byHour)
    }

    private func insights(_ days: [UsageDay], range: UsageInsights.Range = .week) -> UsageInsights {
        UsageInsights(days: days, range: range, today: today, calendar: calendar)
    }

    // MARK: - The range

    /// Every day of the range is present, empty ones as zero, so the bars
    /// keep their spacing and a quiet day reads as quiet, not missing.
    @Test func theRangeHasEveryDayEvenEmptyOnes() {
        let i = insights([day("2026-09-30", TokenCounts(input: 1), cost: ["luna": 1])])
        #expect(i.daily.map(\.date) == ["2026-09-26", "2026-09-27", "2026-09-28", "2026-09-29",
                                        "2026-09-30", "2026-10-01", "2026-10-02"])
        #expect(i.daily.filter { $0.spend > 0 }.count == 1)
    }

    @Test func totalsCoverOnlyTheRange() {
        let i = insights([
            day("2026-09-01", TokenCounts(input: 1000), cost: ["old": 50]),   // outside the week
            day("2026-09-30", TokenCounts(input: 10, output: 5), cost: ["luna": 2], hours: [9: 3]),
            day("2026-10-02", TokenCounts(input: 20), cost: ["luna": 1, "web": 1], hours: [14: 2]),
        ])
        #expect(i.spend == 4)
        #expect(i.tokens == 35)
        #expect(i.responses == 5)
        #expect(i.activeDays == 2)
    }

    // MARK: - Compared with the period before

    @Test func theDeltaComparesWithThePreviousPeriod() {
        let i = insights([
            day("2026-09-19", TokenCounts(input: 1), cost: ["luna": 2]),   // first day of the previous week
            day("2026-10-01", TokenCounts(input: 1), cost: ["luna": 3]),
        ])
        #expect(i.spendChange == 0.5)
    }

    /// No history before the range: nothing to compare, so no delta at all
    /// rather than an infinite one.
    @Test func noPreviousPeriodMeansNoDelta() {
        let i = insights([day("2026-10-01", TokenCounts(input: 1), cost: ["luna": 3])])
        #expect(i.spendChange == nil)
    }

    /// Four days of history are not "the previous 30 days": a delta against
    /// a period only partly recorded would be a wild number.
    @Test func aPartlyRecordedPreviousPeriodMeansNoDelta() {
        let i = insights([
            day("2026-09-24", TokenCounts(input: 1), cost: ["luna": 1]),   // last day of the previous week only
            day("2026-10-01", TokenCounts(input: 1), cost: ["luna": 3]),
        ])
        #expect(i.spendChange == nil)
    }

    // MARK: - Cache

    /// Of everything Claude read as input, how much came from the cache.
    @Test func cacheHitRateIsReadsOverAllInput() {
        let i = insights([day("2026-10-01", TokenCounts(input: 100, output: 999, cacheWrite5m: 50,
                                                        cacheWrite1h: 50, cacheRead: 800), cost: [:])])
        #expect(i.cacheHitRate == 0.8)
    }

    @Test func noInputMeansNoCacheRate() {
        #expect(insights([]).cacheHitRate == nil)
    }

    // MARK: - Projects

    /// Three projects keep their own color; the rest fold into Other, so the
    /// stack never needs a fifth hue.
    @Test func projectsBeyondTheTopThreeFoldIntoOther() {
        let i = insights([day("2026-10-01", TokenCounts(input: 1),
                              cost: ["a": 5, "b": 4, "c": 3, "d": 2, "e": 1])])
        #expect(i.topProjects == ["a", "b", "c"])
        let oct1 = i.dailyByProject.filter { $0.date == "2026-10-01" }
        #expect(oct1.map(\.project) == ["a", "b", "c", UsageInsights.other])
        #expect(oct1.last?.spend == 3)
    }

    @Test func theProjectTableListsEveryProjectWithItsShare() {
        let i = insights([day("2026-10-01", TokenCounts(input: 1), cost: ["a": 3, "b": 1])])
        #expect(i.projects.map(\.name) == ["a", "b"])
        #expect(i.projects.first?.share == 0.75)
    }

    // MARK: - Tokens and models

    @Test func theTokenMixAddsUpToTheWhole() {
        let i = insights([day("2026-10-01", TokenCounts(input: 10, output: 20, cacheWrite5m: 30,
                                                        cacheWrite1h: 0, cacheRead: 40), cost: [:])])
        #expect(i.tokenMix.map(\.kind) == [.cacheRead, .cacheWrite, .output, .input])
        #expect(i.tokenMix.map(\.tokens) == [40, 30, 20, 10])
        #expect(abs(i.tokenMix.map(\.share).reduce(0, +) - 1) < 1e-9)
    }

    @Test func spendByModelUsesMarketingNamesBiggestFirst() {
        let i = insights([
            day("2026-10-01", model: "claude-haiku-4-5", TokenCounts(input: 1_000_000), cost: [:]),
            day("2026-10-02", model: "claude-opus-5-5", TokenCounts(input: 1_000_000), cost: [:]),
        ])
        #expect(i.models.map(\.name) == ["Opus 5.5", "Haiku 4.5"])
        #expect(i.models.first!.spend > i.models.last!.spend)
    }

    // MARK: - When

    /// Monday first, hours 0–23, summed over the range.
    @Test func theHeatmapIsWeekdayByHour() {
        let i = insights([
            day("2026-09-28", TokenCounts(input: 1), cost: [:], hours: [9: 2]),   // Monday
            day("2026-10-02", TokenCounts(input: 1), cost: [:], hours: [9: 1, 22: 4]),   // Friday
        ])
        #expect(i.heatmap.count == 7 * 24)
        #expect(i.heatmap.first { $0.weekday == 0 && $0.hour == 9 }?.responses == 2)
        #expect(i.heatmap.first { $0.weekday == 4 && $0.hour == 22 }?.responses == 4)
        #expect(i.peak?.weekday == 4 && i.peak?.hour == 22)
    }

    @Test func weekdayNamesStartOnMonday() {
        #expect(UsageInsights.weekdayNames(calendar: calendar).first == "Mon")
    }
}
