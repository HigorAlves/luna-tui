import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

#if !APPSTORE
/// Renders each first-run step, light and dark, to PNGs for a person to
/// compare with docs/design/onboarding/onboarding-page.html. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/OnboardingSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct OnboardingSnapshot {
    private func write(_ view: some View, _ name: String, appearance: NSAppearance.Name) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let hosting = NSHostingView(rootView: view.lunaEnvironment())
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func renderEveryStep() throws {
        let probe = OnboardingPermissionProbe(granted: { [.calendar] }, request: { _ in })
        for step in OnboardingStep.allCases {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = OnboardingView(state: .shared, record: OnboardingRecord(defaults: nil), probe: probe, at: step)
                try write(view, "onboarding-\(step.rawValue)-\(look)", appearance: appearance)
            }
        }
    }
}
#endif
