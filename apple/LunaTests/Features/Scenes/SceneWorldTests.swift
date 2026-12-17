import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// The desktop as scenes see it: displays, window frames (never content),
/// the Dock, the pointer. From `ledges`, `surfaces` and friends in scenes.js.
struct SceneWorldTests {

    /// One 1440×900 display, menu bar 24 pt, Dock band 70 pt at the bottom.
    private func world(_ windows: [SceneWindow]) -> SceneWorld {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let display = SceneDisplay(id: 1, frame: frame, visible: CGRect(x: 0, y: 24, width: 1440, height: 806), hasIsland: true)
        return SceneWorld(displays: [display], windows: windows, pointer: CGPoint(x: 700, y: 400))
    }

    @Test func aWindowTopIsALedge() {
        let w = world([SceneWindow(id: 1, frame: CGRect(x: 100, y: 200, width: 500, height: 300))])
        let l = w.ledges(minLength: 40)
        #expect(l.count == 1)
        #expect(l[0].y == 200 && l[0].x0 > 100 && l[0].x1 < 600 && l[0].window == 1)
    }

    /// Front to back: a window in front hides the part of a top edge it covers.
    @Test func aWindowInFrontCutsTheLedgeBehindIt() {
        let w = world([SceneWindow(id: 2, frame: CGRect(x: 300, y: 150, width: 200, height: 300)),   // front
                       SceneWindow(id: 1, frame: CGRect(x: 100, y: 200, width: 500, height: 300))])  // back
        let back = w.ledges(minLength: 40).filter { $0.window == 1 }
        #expect(back.count == 2)
        #expect(back.allSatisfy { $0.x1 <= 300 || $0.x0 >= 500 })
    }

    @Test func aShortSliverIsNotALedge() {
        let w = world([SceneWindow(id: 2, frame: CGRect(x: 120, y: 150, width: 460, height: 300)),
                       SceneWindow(id: 1, frame: CGRect(x: 100, y: 200, width: 500, height: 300))])
        #expect(w.ledges(minLength: 40).filter { $0.window == 1 }.isEmpty)
    }

    @Test func aTopUnderTheMenuBarIsNotALedge() {
        let w = world([SceneWindow(id: 1, frame: CGRect(x: 100, y: 30, width: 500, height: 300))])
        #expect(w.ledges(minLength: 40).isEmpty)
    }

    @Test func somethingFallingLandsOnTheFirstSurfaceBelow() {
        let w = world([SceneWindow(id: 1, frame: CGRect(x: 100, y: 400, width: 500, height: 300))])
        #expect(w.ground(x: 300, from: 100) == 400, "the window top")
        #expect(w.ground(x: 900, from: 100) == 830, "nothing there: the floor, above the Dock")
        #expect(w.ground(x: 300, from: 500) == 830, "already below the window top")
    }

    @Test func aCoverHasRoomOnBothSides() {
        let w = world([SceneWindow(id: 1, frame: CGRect(x: 10, y: 200, width: 400, height: 300)),
                       SceneWindow(id: 2, frame: CGRect(x: 600, y: 200, width: 400, height: 300))])
        #expect(w.covers(size: 64).map(\.id) == [2])
    }

    @Test func pointsAreClampedIntoTheirDisplay() {
        let w = world([])
        let p = w.clamp(CGPoint(x: -50, y: 2000), margin: 20)
        #expect(p.x == 20 && p.y == 830 - 20)
        #expect(w.display(at: CGPoint(x: 700, y: 400))?.id == 1)
        #expect(w.display(at: CGPoint(x: 2000, y: 400)) == nil)
    }

    // MARK: Reading the real desktop

    @Test func screensBecomeTopLeftDisplays() {
        // main 1440×900 at the origin; a second 1920×1080 to its right, bottoms aligned (Cocoa, y up)
        let d = SceneWorldReader.displays(
            screens: [(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 70, width: 1440, height: 806), hasNotch: true),
                      (frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 0, width: 1920, height: 1055), hasNotch: false)],
            mainHeight: 900)
        #expect(d[0].frame == CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(d[0].visible == CGRect(x: 0, y: 24, width: 1440, height: 806), "menu bar on top, Dock below")
        #expect(d[1].frame == CGRect(x: 1440, y: -180, width: 1920, height: 1080), "taller, so it starts above the main one")
        #expect(d[0].hasIsland && !d[1].hasIsland)
    }

    @Test func onlyOrdinaryWindowsOfOtherAppsCount() {
        let info: [[String: Any]] = [
            ["kCGWindowLayer": 0, "kCGWindowOwnerPID": 10, "kCGWindowNumber": 1, "kCGWindowAlpha": 1.0,
             "kCGWindowBounds": ["X": 100, "Y": 200, "Width": 500, "Height": 300]],
            ["kCGWindowLayer": 25, "kCGWindowOwnerPID": 11, "kCGWindowNumber": 2, "kCGWindowAlpha": 1.0,     // a menu bar extra
             "kCGWindowBounds": ["X": 0, "Y": 0, "Width": 30, "Height": 24]],
            ["kCGWindowLayer": 0, "kCGWindowOwnerPID": 99, "kCGWindowNumber": 3, "kCGWindowAlpha": 1.0,     // Luna's own
             "kCGWindowBounds": ["X": 0, "Y": 0, "Width": 600, "Height": 200]],
            ["kCGWindowLayer": 0, "kCGWindowOwnerPID": 12, "kCGWindowNumber": 4, "kCGWindowAlpha": 0.0,     // invisible
             "kCGWindowBounds": ["X": 0, "Y": 0, "Width": 600, "Height": 400]],
            ["kCGWindowLayer": 0, "kCGWindowOwnerPID": 13, "kCGWindowNumber": 5, "kCGWindowAlpha": 1.0,     // a tooltip
             "kCGWindowBounds": ["X": 0, "Y": 0, "Width": 60, "Height": 20]],
        ]
        let w = SceneWorldReader.windows(from: info, ownPID: 99)
        #expect(w.map(\.id) == [1])
        #expect(w.first?.frame == CGRect(x: 100, y: 200, width: 500, height: 300))
    }
}
