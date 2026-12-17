import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Pins the `timeAgo` ladder the integration DTOs share.
struct TimeFormattingTests {

    @Test func underAMinuteUsesTheDefaultLabel() {
        let now = Date()
        #expect(now.addingTimeInterval(-30).shortAgo(from: now) == "just now")
        #expect(now.addingTimeInterval(-59).shortAgo(from: now) == "just now")
    }

    @Test func underAMinuteCanUseACustomLabel() {
        let now = Date()
        #expect(now.addingTimeInterval(-30).shortAgo(from: now, underAMinute: "now") == "now")
    }

    @Test func minutesHoursAndDaysEachGetTheirUnit() {
        let now = Date()
        #expect(now.addingTimeInterval(-60).shortAgo(from: now)     == "1m")
        #expect(now.addingTimeInterval(-90).shortAgo(from: now)     == "1m")
        #expect(now.addingTimeInterval(-3599).shortAgo(from: now)   == "59m")
        #expect(now.addingTimeInterval(-3600).shortAgo(from: now)   == "1h")
        #expect(now.addingTimeInterval(-7200).shortAgo(from: now)   == "2h")
        #expect(now.addingTimeInterval(-86399).shortAgo(from: now)  == "23h")
        #expect(now.addingTimeInterval(-86400).shortAgo(from: now)  == "1d")
        #expect(now.addingTimeInterval(-172800).shortAgo(from: now) == "2d")
    }

    @Test func vercelSaysJustNow() {
        let now = Date()
        let recent = now.addingTimeInterval(-10)
        let vercel = VercelDeployment(id: "d", projectName: "p", url: "u", state: "READY",
                                      createdAt: recent, commitMessage: nil, branch: nil)
        #expect(vercel.timeAgo == "just now")
    }

}
