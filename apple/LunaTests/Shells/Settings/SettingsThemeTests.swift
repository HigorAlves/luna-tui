import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The Settings window wears the chosen buddy's theme, light and dark.
@MainActor
@Suite(.serialized, .tags(.ui))
struct SettingsThemeTests {

    /// `color` as `#RRGGBB` under `appearance`.
    private func hex(_ color: Color, _ appearance: NSAppearance.Name) -> String {
        var out = ""
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            out = RGB(c.redComponent, c.greenComponent, c.blueComponent).hex
        }
        return out
    }

    private func with(_ id: BuddyID, _ body: (BuddyTheme) -> Void) {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        state.buddySettings.buddy = id
        state.buddySettings.resetColors(of: id)
        body(state.theme)
    }

    @Test func theWindowWearsTheBuddysTheme() {
        for id in [BuddyID.luna, .ember, .sprout] {
            with(id) { t in
                #expect(hex(SettingsTheme.accent, .aqua) == t.light.accent, "\(id)")
                #expect(hex(SettingsTheme.accent, .darkAqua) == t.dark.accent, "\(id)")
                #expect(hex(SettingsTheme.onAccent, .aqua) == t.light.onAccent, "\(id)")
                #expect(hex(SettingsTheme.page, .darkAqua) == t.dark.page, "\(id)")
                #expect(hex(SettingsTheme.sidebarTop, .aqua) == t.light.sidebarTop, "\(id)")
                #expect(hex(SettingsTheme.sidebarBottom, .darkAqua) == t.dark.sidebarBottom, "\(id)")
            }
        }
    }

    @Test func switchingBuddyRecoloursTheWindow() {
        var luna = "", sprout = ""
        with(.luna) { _ in luna = hex(SettingsTheme.accent, .aqua) }
        with(.sprout) { _ in sprout = hex(SettingsTheme.accent, .aqua) }
        #expect(luna != sprout)
    }
}
