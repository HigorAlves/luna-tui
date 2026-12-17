import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The daily-spend chart stores the hovered *day*, not the instant under the
/// pointer: every pixel of movement is another instant, and each one used to
/// re-evaluate the whole chart.
@MainActor
struct UsageChartsTests {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
    }

    @Test func everyInstantOfADaySnapsToTheSameValue() {
        let morning = DailySpendChart.snapped(at(22, 0, 1), calendar: calendar)
        let evening = DailySpendChart.snapped(at(22, 23, 59), calendar: calendar)
        #expect(morning == evening, "moving within a bar must not change the hover state")
        #expect(morning != DailySpendChart.snapped(at(23, 0, 1), calendar: calendar))
    }

    /// The snapped value is the date the day's bars are drawn at, so the
    /// hovered day is found by comparing dates that were parsed once.
    @Test func theSnappedValueIsTheDateTheDaysBarsUse() {
        #expect(DailySpendChart.snapped(at(22, 15, 30), calendar: calendar)
                == UsageInsights.date("2026-09-22", calendar: calendar))
    }

    @Test func noPointerMeansNoDay() {
        #expect(DailySpendChart.snapped(nil, calendar: calendar) == nil)
    }
}
