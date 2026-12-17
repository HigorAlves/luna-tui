import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The Usage charts' single-hue colours — the accent, a meter's track, the
/// heatmap ramp — are the chosen buddy's. The categorical series is a
/// validated colourblind-safe set and stays the same for every buddy.
@MainActor
@Suite(.serialized, .tags(.serial))
struct ChartPaletteTests {

    private func hex(_ color: Color, _ appearance: NSAppearance.Name) -> String {
        var out = ""
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            out = RGB(c.redComponent, c.greenComponent, c.blueComponent).hex
        }
        return out
    }

    @Test(arguments: [BuddyID.luna, .ember, .pixel])
    func theSingleHueColoursAreTheBuddys(_ id: BuddyID) {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        state.buddySettings.buddy = id
        state.buddySettings.resetColors(of: id)
        let t = state.theme
        #expect(hex(ChartPalette.accent, .aqua) == t.light.accent)
        #expect(hex(ChartPalette.accent, .darkAqua) == t.dark.accent)
        #expect(hex(ChartPalette.track, .aqua) == t.light.track)
        #expect(ChartPalette.ramp.map { hex($0, .aqua) } == t.light.ramp)
        #expect(ChartPalette.ramp.map { hex($0, .darkAqua) } == t.dark.ramp)
    }

    @Test func theSeriesIsTheSameForEveryBuddy() {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        var seen: Set<[String]> = []
        for id in BuddyID.allCases {
            state.buddySettings.buddy = id
            seen.insert(ChartPalette.series.map { hex($0, .aqua) })
        }
        #expect(seen.count == 1)
        #expect(seen.first?.count == 4)
    }
}
