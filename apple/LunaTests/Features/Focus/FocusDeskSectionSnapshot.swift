import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore

/// Renders Settings → Focus's While focusing section to PNGs for a person
/// to compare with the plan's mockup: a desk and two apps chosen, no desk
/// saved yet, and the App Store build. Drawn through an `NSHostingView`:
/// the picker and the menu are AppKit controls. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/FocusDeskSectionSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct FocusDeskSectionSnapshot {

    private func desk(_ name: String) -> DeskSummary {
        DeskSummary(id: UUID(), name: name, slot: 1, apps: [], displays: [], windowCount: 3, displayShape: "",
                    openMissingApps: false, offerOnConnect: false)
    }

    @Test func renderEachStateLightAndDark() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let coding = desk("Coding")
        let running = [AppChoice(id: "com.apple.mail", name: "Mail"), AppChoice(id: "com.apple.Music", name: "Music")]
        let states: [(String, [DeskSummary], UUID?, [String], Bool)] = [
            ("chosen", [desk("Call"), coding], coding.id, ["com.apple.mail", "com.apple.Notes", "com.apple.MobileSMS"], true),
            ("no-desks", [], nil, [], true),
            ("app-store", [], nil, [], false),
        ]
        for (state, desks, chosen, hidden, available) in states {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = FocusDeskSection(deskID: .constant(chosen), hidden: .constant(hidden), desks: desks,
                                            available: available, running: { running })
                    .padding(28)
                    .frame(width: 556)
                    .background(SettingsTheme.page)
                let hosting = NSHostingView(rootView: view.lunaEnvironment())
                hosting.appearance = NSAppearance(named: appearance)
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                hosting.layoutSubtreeIfNeeded()
                let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("focus-desk-\(state)-\(name).png"))
            }
        }
    }
}
