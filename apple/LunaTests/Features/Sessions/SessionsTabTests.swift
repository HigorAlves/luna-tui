import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Sessions tab: every session, the plan limits and what they cost
/// (docs/design/island/island-redesign.html, "Sessions").
@Suite
struct SessionsTabTests {

    private let calendar = Calendar.current
    private var today: Date { calendar.date(bySettingHour: 9, minute: 52, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))! }

    private func day(_ back: Int, cost: Double) -> UsageDay {
        let d = calendar.date(byAdding: .day, value: -back, to: today)!
        var u = UsageDay(date: UsageTracker.dayString(from: d), byModel: [:])
        u.costByProject = ["luna": cost]
        return u
    }

    // MARK: - Spend

    /// The chart said "30 days" over 14 bars, and a day without usage was
    /// simply missing, shifting every bar after it.
    @Test func fourteenBarsOneADayEndingToday() {
        let s = SessionsSpend.summary(days: [day(20, cost: 9), day(3, cost: 2), day(0, cost: 6.58)], now: today)
        #expect(s.bars.count == 14)
        #expect(s.bars.last == 6.58)
        #expect(s.bars[13 - 3] == 2)
        #expect(s.bars.filter { $0 == 0 }.count == 12, "missing days are zero, not skipped")
        #expect(s.today == 6.58)
        #expect(abs(s.fourteenDays - 8.58) < 0.0001, "day 20 is outside the window")
    }

    @Test func noUsageTodayIsZero() {
        let s = SessionsSpend.summary(days: [day(1, cost: 3)], now: today)
        #expect(s.today == 0)
        #expect(s.bars.last == 0)
    }

    @Test func moneyReadsLikeAReceipt() {
        #expect(SessionsSpend.money(6.58) == "$6.58")
        #expect(SessionsSpend.money(0) == "$0.00")
        #expect(SessionsSpend.money(124.4) == "$124")
    }

    // MARK: - Limits

    @Test(arguments: [("five_hour", "5-hour"), ("seven_day", "Weekly"), ("seven_day_opus", "Weekly Opus"),
                      ("seven_day_sonnet", "Weekly Sonnet")])
    func limitsAreNamedInWords(_ kind: String, _ label: String) {
        #expect(PlanLimitText.label(RateLimitWindow(kind: kind, percentUsed: 1, resetsAt: nil)) == label)
    }

    /// The reset time used to live in a tooltip.
    @Test func theResetIsOnScreen() {
        let later = calendar.date(bySettingHour: 16, minute: 40, second: 0, of: today)!
        let w = RateLimitWindow(kind: "five_hour", percentUsed: 64, resetsAt: later)
        #expect(PlanLimitText.detail(w, now: today) == "64% · resets " + later.formatted(date: .omitted, time: .shortened))
        let nextWeek = calendar.date(byAdding: .day, value: 3, to: today)!
        let weekly = RateLimitWindow(kind: "seven_day", percentUsed: 31, resetsAt: nextWeek)
        #expect(PlanLimitText.detail(weekly, now: today) == "31% · resets " + nextWeek.formatted(.dateTime.weekday(.abbreviated)))
        #expect(PlanLimitText.detail(RateLimitWindow(kind: "five_hour", percentUsed: 5, resetsAt: nil), now: today) == "5%")
    }

    // MARK: - Rows

    @Test func fiveRowsThenACount() {
        #expect(SessionsTab.visible(count: 4) == (4, 0))
        #expect(SessionsTab.visible(count: 5) == (5, 0))
        #expect(SessionsTab.visible(count: 9) == (4, 5), "four rows and a line saying five more")
    }
}
