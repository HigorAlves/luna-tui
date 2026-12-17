import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Settings → Focus, While focusing: the desk picker and the apps hidden.
struct FocusDeskSectionTests {

    private func desk(_ name: String, _ id: UUID = UUID()) -> DeskSummary {
        DeskSummary(id: id, name: name, slot: 0, apps: [], displays: [], windowCount: 0, displayShape: "",
                    openMissingApps: false, offerOnConnect: false)
    }

    @Test func theChosenDeskIsPickedAndOneSinceDeletedReadsAsNone() {
        let coding = desk("Coding")
        #expect(FocusDeskSection.selection(coding.id, among: [desk("Call"), coding]) == coding.id)
        #expect(FocusDeskSection.selection(UUID(), among: [coding]) == nil)
        #expect(FocusDeskSection.selection(nil, among: [coding]) == nil)
    }

    /// Add offers the apps running now by name, once each, never Luna and
    /// never one already chosen.
    @Test func addOffersTheRunningAppsNotChosenYet() {
        let running = [AppChoice(id: "com.apple.mail", name: "Mail"),
                       AppChoice(id: "dev.higoralves.Luna", name: "Luna"),
                       AppChoice(id: "com.tinyspeck.slackmacgap", name: "Slack"),
                       AppChoice(id: "com.apple.Music", name: "Music"),
                       AppChoice(id: "com.apple.mail", name: "Mail")]
        #expect(AppTokens.offered(running: running, chosen: ["com.tinyspeck.slackmacgap"], own: "dev.higoralves.Luna")
                .map(\.name) == ["Mail", "Music"])
    }
}
