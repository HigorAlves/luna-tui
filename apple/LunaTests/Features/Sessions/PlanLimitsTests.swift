import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The plan limits kept between measures: across launches, and updated by a
/// Luna-run session's rate-limit events.
struct PlanLimitsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aReadingSurvivesARelaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "PlanLimitsTests-\(UUID())"))
        let kept = PlanLimits([RateLimitWindow(kind: "five_hour", percentUsed: 64, resetsAt: now.addingTimeInterval(3600))], measuredAt: now)
        kept.save(to: defaults)
        #expect(PlanLimits.load(from: defaults) == kept)
        #expect(PlanLimits.load(from: try #require(UserDefaults(suiteName: "PlanLimitsTests-empty-\(UUID())"))) == nil)
    }

    /// A window whose reset has passed says nothing any more.
    @Test func aWindowPastItsResetIsLeftOut() {
        let limits = PlanLimits(windows: [.init(kind: "five_hour", percentUsed: 90, resetsAt: now.addingTimeInterval(-60)),
                                          .init(kind: "seven_day", percentUsed: 31, resetsAt: now.addingTimeInterval(86_400)),
                                          .init(kind: "other", percentUsed: 5, resetsAt: nil)], measuredAt: now)
        #expect(limits.current(now: now).map(\.kind) == ["seven_day", "other"])
    }

    @Test func aRateLimitEventMovesTheResetAndARefusalFillsTheWindow() {
        let later = now.addingTimeInterval(7200)
        let base = PlanLimits(windows: [.init(kind: "five_hour", percentUsed: 64, resetsAt: now)], measuredAt: now)
        let allowed = base.applying(kind: "five_hour", rejected: false, resetsAt: later)
        #expect(allowed.windows == [.init(kind: "five_hour", percentUsed: 64, resetsAt: later)])
        #expect(base.applying(kind: "five_hour", rejected: true, resetsAt: later).windows.first?.percentUsed == 100)
        #expect(base.applying(kind: "seven_day", rejected: false, resetsAt: later) == base, "an allowed window not read yet adds nothing")
        #expect(base.applying(kind: "seven_day", rejected: true, resetsAt: later).windows.last
                == .init(kind: "seven_day", percentUsed: 100, resetsAt: later))
        #expect(base.applying(kind: nil, rejected: true, resetsAt: later) == base)
        #expect(allowed.measuredAt == now, "the percentages keep the time they were read")
    }

    @Test func theAgeSaysTheTimeOrTheDay() {
        let morning = Calendar.current.date(bySettingHour: 9, minute: 5, second: 0, of: now)!
        #expect(PlanLimits.asOf(morning, now: morning.addingTimeInterval(600)) == "as of \(morning.formatted(date: .omitted, time: .shortened))")
        #expect(PlanLimits.asOf(morning, now: morning.addingTimeInterval(3 * 86_400)).hasPrefix("as of \(morning.formatted(.dateTime.weekday(.abbreviated)))"))
    }
}
