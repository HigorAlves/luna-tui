import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore

/// Renders Apple Intelligence's question at Start and the "What each is good
/// at" table to PNGs, light and dark, to compare with `HarnessApple.dc.html`
/// panels 3 and 4. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/HarnessAppleSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct HarnessAppleSnapshot {
    private func write(_ view: some View, _ name: String, dark: Bool) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let hosting = NSHostingView(rootView: view.padding(22).background(dark ? Color(hex: "#1C1B22") : Color(hex: "#ECEAF2")).lunaEnvironment())
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func renderTheStartQuestionLightAndDark() throws {
        let q = AppleStartQuestion(taskId: UUID(), ticket: "LUNA-41 · Move the board onto eight stages",
                                   reasons: ["6 subtasks and 4 acceptance criteria", "Its recipe, orc flow, plans and opens a pull request"],
                                   offer: .claudeCode)
        for dark in [false, true] {
            let sheet = AppleStartSheet(question: q, onAnyway: {}, onOffer: {})
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.16), radius: 16, y: 12)
            try write(sheet, "apple-start-question-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    @Test func renderWhatEachIsGoodAtLightAndDark() throws {
        for dark in [false, true] {
            try write(HarnessLearnMore().background(SettingsTheme.page), "apple-learn-more-\(dark ? "dark" : "light")", dark: dark)
        }
    }
}
