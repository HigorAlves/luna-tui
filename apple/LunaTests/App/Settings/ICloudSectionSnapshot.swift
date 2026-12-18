import Testing
import LunaDesign
import SwiftUI
import AppKit
import CloudKit
@testable import Luna
import LunaCore

/// Renders Settings → General → iCloud in each of its states to PNGs for a
/// person to look at. Drawn through an `NSHostingView`: the switch is an
/// AppKit control, which `ImageRenderer` can't draw.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/ICloudSectionSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ICloudSectionSnapshot {

    @Test func renderEachStateLightAndDark() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let states: [(String, Bool, Bool, CKAccountStatus?)] = [
            ("on", true, true, .available),
            ("off", false, true, .available),
            ("signed-out", true, true, .noAccount),
            ("not-entitled", true, false, nil),
        ]
        for (state, isOn, entitled, account) in states {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = ICloudSection(isOn: .constant(isOn), entitled: entitled, testHost: false, account: account)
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
                try png.write(to: dir.appendingPathComponent("icloud-\(state)-\(name).png"))
            }
        }
    }
}
