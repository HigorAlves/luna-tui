import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// Where the island goes for the screens there are.
///
/// The panel's frame and the notch's size were worked out once, at launch.
/// Plug a display in, shut the lid beside one, change the resolution, and the
/// island stayed where the notch used to be. `IslandPlacement` is that sum as
/// a function of the screens alone, so a change of screens is the same sum
/// done again — and it is checked here without a screen in sight.
@MainActor
@Suite
struct IslandPlacementTests {

    /// A 14" MacBook Pro: 1512 pt wide, a 200 pt notch, 656 pt of menu bar on
    /// each side of it.
    private func builtIn(at origin: CGPoint = .zero, isMain: Bool = false) -> IslandScreen {
        IslandScreen(frame: CGRect(origin: origin, size: CGSize(width: 1512, height: 982)),
                     safeAreaTop: 37, auxLeft: 656, auxRight: 656, isMain: isMain)
    }

    /// An external display: no notch, so no safe area and no auxiliary areas.
    private func external(at origin: CGPoint = .zero, isMain: Bool = false) -> IslandScreen {
        IslandScreen(frame: CGRect(origin: origin, size: CGSize(width: 2560, height: 1440)), isMain: isMain)
    }

    private let panel = IslandWindowController.panelSize

    // MARK: - Which screen

    @Test func theIslandHangsFromTheTopCentreOfTheNotchedScreen() throws {
        let placement = try #require(IslandPlacement(screens: [builtIn(isMain: true)]))
        #expect(placement.screenFrame == CGRect(x: 0, y: 0, width: 1512, height: 982))
        #expect(placement.panelFrame == CGRect(x: 756 - panel.width / 2, y: 982 - panel.height,
                                               width: panel.width, height: panel.height))
        #expect(placement.notchWidth == 200)
        #expect(placement.notchHeight == 37)
    }

    /// A display plugged in beside the MacBook, and made the main one: the
    /// island stays on the notch, wherever the arrangement puts that screen.
    @Test func theNotchedScreenWinsOverTheMainOne() throws {
        let screens = [external(isMain: true), builtIn(at: CGPoint(x: 2560, y: 458))]
        let placement = try #require(IslandPlacement(screens: screens))
        #expect(placement.screenFrame == screens[1].frame)
        // Its centre is 2560 + 756 across and its top 458 + 982 up: the panel
        // hangs from that screen's top, not the desktop's.
        #expect(placement.panelFrame == CGRect(x: 3316 - panel.width / 2, y: 1440 - panel.height,
                                               width: panel.width, height: panel.height))
        #expect(placement.notchWidth == 200)
    }

    /// The lid shut beside an external display: the notch is gone, and the
    /// island moves to the screen that is left with a notch of its own making.
    @Test func withTheLidShutTheIslandMovesToTheMainScreen() throws {
        let open = try #require(IslandPlacement(screens: [builtIn(isMain: true), external(at: CGPoint(x: 1512, y: 0))]))
        let shut = try #require(IslandPlacement(screens: [external(isMain: true)]))
        #expect(shut != open)
        #expect(shut.screenFrame == CGRect(x: 0, y: 0, width: 2560, height: 1440))
        #expect(shut.panelFrame == CGRect(x: 1280 - panel.width / 2, y: 1440 - panel.height,
                                          width: panel.width, height: panel.height))
        #expect(shut.notchWidth == IslandConst.notchWidth)
        #expect(shut.notchHeight == IslandConst.notchHeight)
    }

    // MARK: - The camera

    /// The header leaves a gap only where there is a camera to clear.
    @Test func onlyANotchedScreenHasACamera() throws {
        #expect(try #require(IslandPlacement(screens: [builtIn(isMain: true)])).hasCamera)
        #expect(try !#require(IslandPlacement(screens: [external(isMain: true)])).hasCamera)
    }

    @Test func withNoNotchAnywhereTheMainScreenTakesIt() throws {
        let screens = [external(), external(at: CGPoint(x: 2560, y: 0), isMain: true)]
        #expect(try #require(IslandPlacement(screens: screens)).screenFrame == screens[1].frame)
    }

    @Test func withNoMainScreenEitherTheFirstTakesIt() throws {
        let screens = [external(), external(at: CGPoint(x: 2560, y: 0))]
        #expect(try #require(IslandPlacement(screens: screens)).screenFrame == screens[0].frame)
    }

    /// The lid shut with nothing plugged in, or the displays half-way through
    /// a change. The poll loop used to force-unwrap `NSScreen.main` on every
    /// tick; with no placement it now skips the tick.
    @Test func noScreenIsNoPlacement() {
        #expect(IslandPlacement(screens: []) == nil)
    }

    // MARK: - A screen that changes

    /// "More Space" on the same display: a wider screen, a narrower notch in
    /// points, the same top centre.
    @Test func aNewResolutionMovesThePanelAndResizesTheNotch() throws {
        let before = try #require(IslandPlacement(screens: [builtIn(isMain: true)]))
        let scaled = IslandScreen(frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
                                  safeAreaTop: 44, auxLeft: 781, auxRight: 781, isMain: true)
        let after = try #require(IslandPlacement(screens: [scaled]))
        #expect(after.panelFrame.midX == 900)
        #expect(after.panelFrame.maxY == 1169)
        #expect(after.panelFrame.size == before.panelFrame.size, "the panel itself never resizes")
        #expect(after.notchWidth == 238)
        #expect(after.notchHeight == 44)
    }

    // MARK: - The real screens

    /// Scenes ask `IslandGeometry` where the island is. Two answers to that
    /// question would put the buddy's way out of the island beside the island.
    @Test(.tags(.ui), .enabled(if: !NSScreen.screens.isEmpty, "needs a screen")) func theIslandAndItsScenesChooseTheSameScreen() throws {
        let placement = try #require(IslandPlacement(screens: IslandScreen.current))
        #expect(placement.screenFrame == IslandGeometry.screen.frame)
    }
}
