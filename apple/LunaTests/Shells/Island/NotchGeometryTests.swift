import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// `notchWidth(for:)` guarded on `w > 0`, which is true for every screen ever
/// made, so the `IslandConst.notchWidth` fallback was unreachable. On any
/// display without a notch both auxiliary top areas are nil, `aux` is 0, and the
/// function handed back `screen.frame.width` — the island became a full-width
/// black bar with the buddy parked thousands of points off-screen.
@Suite
struct NotchGeometryTests {

    @Test func aScreenWithNoAuxiliaryAreasFallsBackToTheSyntheticNotch() {
        // A 5120pt ultra-wide: no notch, so AppKit reports neither aux area.
        #expect(IslandWindowController.notchWidth(screenWidth: 5120, auxLeft: nil, auxRight: nil)
                == IslandConst.notchWidth)
        // The pre-fix code returned the whole screen here.
        #expect(IslandWindowController.notchWidth(screenWidth: 5120, auxLeft: nil, auxRight: nil) != 5120)
    }

    @Test func aNotchedScreenReportsTheGapBetweenTheTwoAuxiliaryAreas() {
        // 14" MacBook Pro: 1512pt wide, ~200pt notch → 656pt of menu bar each side.
        let w = IslandWindowController.notchWidth(screenWidth: 1512, auxLeft: 656, auxRight: 656)
        #expect(w == 200)
    }

    @Test func oneMissingAuxiliaryAreaIsNotTrusted() {
        // Half-reported geometry is not a notch measurement; don't invent one.
        #expect(IslandWindowController.notchWidth(screenWidth: 1512, auxLeft: 656, auxRight: nil)
                == IslandConst.notchWidth)
        #expect(IslandWindowController.notchWidth(screenWidth: 1512, auxLeft: nil, auxRight: 656)
                == IslandConst.notchWidth)
    }

    @Test func auxiliaryAreasThatLeaveNoGapFallBack() {
        #expect(IslandWindowController.notchWidth(screenWidth: 1512, auxLeft: 756, auxRight: 756)
                == IslandConst.notchWidth)
    }

    @Test func notchHeightFallsBackWhenThereIsNoTopSafeArea() {
        #expect(IslandWindowController.notchHeight(safeAreaTop: 0) == IslandConst.notchHeight)
        #expect(IslandWindowController.notchHeight(safeAreaTop: 37) == 37)
    }
}
