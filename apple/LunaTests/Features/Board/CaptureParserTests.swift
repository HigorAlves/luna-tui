import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Quick capture reads its tokens on the Mac and lifts them out of the title.
struct CaptureParserTests {
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 9))!

    @Test func everyTokenIsReadAndTheTitleIsWhatIsLeft() {
        let p = CaptureParser.parse("Review launch plan tomorrow at 9am #Deep work @luna-notch =45m !high",
                                    labels: ["Deep work", "Admin"], projects: ["luna-notch", "site"], now: now)
        #expect(p.title == "Review launch plan")
        #expect(p.labels == ["Deep work"] && p.project == "luna-notch" && p.estimateMinutes == 45 && p.priority == .high)
        #expect(p.day == "2026-10-22" && p.startMinute == 9 * 60)
        #expect(p.tokens.map(\.kind) == [.date, .label, .project, .estimate, .priority])
    }

    @Test func anUnknownLabelIsOneWordAndNew() {
        let p = CaptureParser.parse("Order printer ink #errands now", labels: ["Deep work"], now: now)
        #expect(p.labels == ["errands"] && p.title.hasPrefix("Order printer ink"))
    }

    @Test func aDayWithoutATimeHasNoTimebox() {
        let p = CaptureParser.parse("Call the accountant friday", now: now)
        #expect(p.day == "2026-10-23" && p.startMinute == nil && p.title == "Call the accountant")
    }

    /// The detector reads "tomorrow" and "friday" against the real clock; the
    /// parser's `now` is what they mean. An absolute date stays as written.
    @Test func relativeDaysAreReadFromNowNotTheClock() {
        #expect(CaptureParser.parse("Ship it tomorrow", now: now).day == "2026-10-22")
        #expect(CaptureParser.parse("Ship it monday", now: now).day == "2026-10-26")
        #expect(CaptureParser.parse("Ship it on November 3, 2026", now: now).day == "2026-11-03")
    }

    @Test func estimatesReadTheUsualWays() {
        #expect(CaptureParser.minutes("45m") == 45 && CaptureParser.minutes("1h30m") == 90)
        #expect(CaptureParser.minutes("1.5h") == 90 && CaptureParser.minutes("2h") == 120 && CaptureParser.minutes("90") == 90)
        #expect(CaptureParser.parse("Outline the report =1h", now: now).estimateMinutes == 60)
        #expect(CaptureParser.parse("x=5 is not an estimate", now: now).estimateMinutes == nil, "only a token on its own")
    }

    @Test func plainTextIsJustATitle() {
        let p = CaptureParser.parse("Buy milk", now: now)
        #expect(p == CaptureParser.Parsed(title: "Buy milk"))
        #expect(CaptureParser.hasTime("at 10am") && CaptureParser.hasTime("14:30") && !CaptureParser.hasTime("tomorrow"))
    }

    @Test func anUnknownProjectStaysInTheTitle() {
        let p = CaptureParser.parse("Email @dana about the venue", projects: ["luna-notch"])
        #expect(p.project == nil && p.title == "Email @dana about the venue", "no such project: the words are kept")
        #expect(CaptureParser.parse("Fix it @luna-notch", projects: ["luna-notch"]).project == "luna-notch")
    }
}
