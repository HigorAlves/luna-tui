import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// The two ways a place on the desktop is written down, and the one spot a
/// value crosses between them.
///
/// The island found the window under a drag in the window server's list and
/// flipped its bounds into AppKit's y-up space — right for the highlight it
/// draws, and wrong for snapping, which remembers a frame and gives it back to
/// Accessibility in y-down. On one screen that showed only as a window restored
/// at the wrong height. These tests stand two screens one above the other,
/// where the same mistake also picks the wrong display.
@MainActor
@Suite(.serialized)
struct DesktopSpaceTests {

    // The MacBook's screen is 1512 × 982 under a 38 pt menu bar, the external
    // display 1920 × 1080 under a 25 pt one. Frames are AppKit's, as NSScreen
    // gives them.

    /// The MacBook is the primary screen and the external display stands above it.
    private var externalAbove: DesktopSpace {
        DesktopSpace(screens: [
            .init(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                  visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944)),
            .init(frame: CGRect(x: -204, y: 982, width: 1920, height: 1080),
                  visibleFrame: CGRect(x: -204, y: 982, width: 1920, height: 1055)),
        ])
    }

    /// The external display is the primary screen and the MacBook sits below it.
    private var builtInBelow: DesktopSpace {
        DesktopSpace(screens: [
            .init(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                  visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055)),
            .init(frame: CGRect(x: 204, y: -982, width: 1512, height: 982),
                  visibleFrame: CGRect(x: 204, y: -982, width: 1512, height: 944)),
        ])
    }

    // MARK: - The flip

    @Test func theFlipMeasuresFromThePrimaryScreenWhicheverScreenARectIsOn() {
        let desktop = externalAbove
        // The upper screen, whole: above the primary's top, so y-down it is negative.
        #expect(desktop.flipped(CGRect(x: -204, y: 982, width: 1920, height: 1080))
                == CGRect(x: -204, y: -1080, width: 1920, height: 1080))
        #expect(desktop.flipped(CGPoint(x: 500, y: 1582)) == CGPoint(x: 500, y: -600))
    }

    @Test func flippingTwiceIsWhereItStarted() {
        let rect = CGRect(x: 100, y: -900, width: 800, height: 600)
        #expect(externalAbove.flipped(externalAbove.flipped(rect)) == rect)
        #expect(builtInBelow.flipped(builtInBelow.flipped(rect)) == rect)
    }

    // MARK: - Which screen a window tiles onto

    @Test func aWindowTilesOntoTheScreenHoldingItsCentre() {
        let desktop = externalAbove
        // Menu bars come off the top, which y-down is the smaller y.
        #expect(desktop.usableArea(forWindow: CGRect(x: 100, y: 100, width: 800, height: 600))
                == CGRect(x: 0, y: 38, width: 1512, height: 944))
        #expect(desktop.usableArea(forWindow: CGRect(x: 100, y: -900, width: 800, height: 600))
                == CGRect(x: -204, y: -1055, width: 1920, height: 1055))
    }

    /// What the drag used to hand over. The frame's centre, read y-down, lies
    /// below both screens — on the real desktop that fell back to the main
    /// screen, which is the wrong one half the time.
    @Test func theSameWindowWrittenYUpLandsOnNoScreen() {
        let desktop = externalAbove
        let listed = CGRect(x: 100, y: -900, width: 800, height: 600)
        #expect(desktop.flipped(listed) == CGRect(x: 100, y: 1282, width: 800, height: 600))
        #expect(desktop.usableArea(forWindow: desktop.flipped(listed)) == nil)
    }

    @Test func aWindowOffEveryScreenHasNoUsableArea() {
        #expect(externalAbove.usableArea(forWindow: CGRect(x: 5000, y: 100, width: 800, height: 600)) == nil)
        #expect(DesktopSpace(screens: []).usableArea(forWindow: CGRect(x: 0, y: 0, width: 10, height: 10)) == nil)
    }

    // MARK: - Every display, in the order the keys walk

    /// `NSScreen.screens` puts the primary first wherever it stands; the
    /// display keys and a desk's display index go left to right.
    @Test func theUsableAreasRunLeftToRightWhateverOrderMacOSListsThem() {
        // The external display stands above and 204 pt left of the MacBook.
        #expect(externalAbove.usableAreas == [
            CGRect(x: -204, y: -1055, width: 1920, height: 1055),
            CGRect(x: 0, y: 38, width: 1512, height: 944),
        ])
        // The MacBook below, 204 pt in from the external display's left edge.
        #expect(builtInBelow.usableAreas == [
            CGRect(x: 0, y: 25, width: 1920, height: 1055),
            CGRect(x: 204, y: 1118, width: 1512, height: 944),
        ])
    }

    @Test func screensSharingALeftEdgeRunTopToBottom() {
        let stacked = DesktopSpace(screens: [
            .init(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                  visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944)),
            .init(frame: CGRect(x: 0, y: 982, width: 1512, height: 982),
                  visibleFrame: CGRect(x: 0, y: 982, width: 1512, height: 944)),
        ])
        #expect(stacked.usableAreas == [
            CGRect(x: 0, y: -944, width: 1512, height: 944),
            CGRect(x: 0, y: 38, width: 1512, height: 944),
        ])
        #expect(DesktopSpace(screens: []).usableAreas.isEmpty)
    }

    /// Unlike `usableArea(forWindow:)`, which looks only at the centre, the
    /// index says where most of the window is: what a display move starts from.
    @Test func aWindowBelongsToTheScreenHoldingMostOfIt() {
        let desktop = externalAbove   // y-down: the external display spans -1080…0, the MacBook 0…982
        #expect(desktop.screenIndex(forWindow: CGRect(x: 100, y: -300, width: 800, height: 400)) == 0,
                "300 pt on the external display, 100 on the MacBook")
        #expect(desktop.screenIndex(forWindow: CGRect(x: 100, y: -100, width: 800, height: 400)) == 1,
                "100 pt on the external display, 300 on the MacBook")
        #expect(desktop.screenIndex(forWindow: CGRect(x: 1400, y: 500, width: 400, height: 300)) == 1,
                "mostly off every screen, but the part that is on one counts")
        #expect(desktop.screenIndex(forWindow: CGRect(x: 5000, y: 100, width: 800, height: 600)) == nil)
        #expect(DesktopSpace(screens: []).screenIndex(forWindow: CGRect(x: 0, y: 0, width: 10, height: 10)) == nil)
    }

    // MARK: - The window under the pointer

    /// The island sits on the lower screen here, whose top is the bottom of the
    /// primary one. Measuring from the island's screen instead of the primary
    /// looked for the window a whole screen away, and found the one up there.
    @Test func thePointerFindsTheWindowOnTheScreenBelowThePrimary() throws {
        let decoy = ListedWindow(bounds: CGRect(x: 300, y: 60, width: 800, height: 600), pid: 3, number: 30)
        let target = ListedWindow(bounds: CGRect(x: 300, y: 1180, width: 800, height: 600), pid: 7, number: 31)
        // 120 pt below the primary's bottom edge, AppKit's y-up.
        let pointer = CGPoint(x: 700, y: -120)
        #expect(builtInBelow.window(under: pointer, among: [decoy, target]) == target)
    }

    @Test func theFrontmostAcceptedWindowUnderThePointerIsTheOnePicked() {
        let front = ListedWindow(bounds: CGRect(x: 0, y: 0, width: 400, height: 400), pid: 1, number: 10)
        let back = ListedWindow(bounds: CGRect(x: 0, y: 0, width: 900, height: 900), pid: 2, number: 11)
        let desktop = externalAbove
        let pointer = CGPoint(x: 200, y: 982 - 200)
        #expect(desktop.window(under: pointer, among: [front, back]) == front, "the list runs front to back")
        #expect(desktop.window(under: pointer, among: [front, back], where: { $0.pid != 1 }) == back,
                "Luna's own panels and the menu bar's extras are passed over")
        #expect(desktop.window(under: CGPoint(x: 1400, y: 100), among: [front, back]) == nil)
    }

    @Test func aRowOfTheWindowServersListIsReadAsItIsWritten() throws {
        let info: [String: Any] = [
            kCGWindowBounds as String: ["X": CGFloat(100), "Y": CGFloat(-900), "Width": CGFloat(800), "Height": CGFloat(600)],
            kCGWindowOwnerPID as String: pid_t(7),
            kCGWindowNumber as String: CGWindowID(31),
        ]
        #expect(ListedWindow(info: info)
                == ListedWindow(bounds: CGRect(x: 100, y: -900, width: 800, height: 600), pid: 7, number: 31))
        #expect(ListedWindow(info: [kCGWindowOwnerPID as String: pid_t(7)]) == nil, "a row with no bounds is not a window")
    }

    // MARK: - What the drag is handed

    /// The island's own lookup, over a list and a desktop that are not there.
    private func lookup(_ listed: Box<[ListedWindow]>, on desktop: DesktopSpace) -> WindowLookup {
        WindowLookup(
            rows: { _, number in
                AnySequence(listed.value.filter { number == kCGNullWindowID || $0.number == number })
            },
            desktop: { desktop }
        )
    }

    /// The frame a drag carries is the one `SnapController` remembers and gives
    /// back to Accessibility, so it leaves the list as it is written there.
    @Test func aDraggedWindowKeepsTheBoundsTheWindowServerListsItWith() throws {
        let bounds = CGRect(x: 100, y: -900, width: 800, height: 600)
        let listed = Box([ListedWindow(bounds: bounds, pid: 7, number: 31)])
        let windows = lookup(listed, on: externalAbove)

        let picked = try #require(windows.probe(CGPoint(x: 500, y: 982 + 890)))
        #expect(picked == DraggedWindow(id: 7, frame: bounds, windowID: 31))
        #expect(windows.track(picked) == bounds, "followed in the space it was picked up in")

        listed.value = []
        #expect(windows.track(picked) == nil, "a window that has closed is not followed")
        #expect(windows.track(DraggedWindow(id: 7, frame: bounds)) == nil, "nor one that was never on the list")
    }

    // MARK: - The whole drag

    /// A window on the upper screen, carried to the notch on the lower one and
    /// dropped on the left half. The session is given the island's own probe
    /// and tracker, so every frame the controller sees has come the way a real
    /// one does: flip it on that way and the window tiles onto the wrong
    /// screen and is restored a screen's height from where it was.
    @Test func aWindowDraggedFromTheUpperScreenTilesThereAndIsRestoredThere() throws {
        let desktop = externalAbove
        let listed = Box([ListedWindow(bounds: CGRect(x: 100, y: -900, width: 800, height: 600), pid: 7, number: 31)])
        let windows = lookup(listed, on: desktop)
        let moves = Box<[CGRect]>([])
        let controller = SnapController(
            mover: { _, target in moves.value.append(target); return .success(target) },
            displays: { desktop.usableAreas },
            displayOf: { desktop.screenIndex(forWindow: $0.frame) }
        )
        let coordinator = SnapCoordinator(controller: controller, focusedWindow: { nil })
        // The open island, top centre of the MacBook's screen, as the island
        // reports it: y-up, 640 × 248 under the screen's top at 982.
        let island = CGRect(x: 436, y: 734, width: 640, height: 248)
        let zone = SnapPaletteGeometry.zoneRect(card: 0, frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12))
        let leftZone = CGPoint(x: island.minX + zone.midX, y: island.maxY - zone.midY)
        let clock = Box<TimeInterval>(0)
        let session = SnapSession(
            probe: windows.probe,
            track: windows.track,
            notchRect: { island },
            now: { clock.value }
        )
        session.onRelease = { release, window in
            if case .frame(let frame, let display) = release { coordinator.apply(frame: frame, to: window, display: display) }
        }

        // Picked up by its title bar: 10 pt below the window's top, which y-up
        // is 890 pt above the primary screen's.
        session.mouseDown(at: CGPoint(x: 500, y: 982 + 890))
        #expect(session.phase == .tracking, "the pointer found the window")
        session.mouseDragged(at: CGPoint(x: 500, y: 982 + 890))
        #expect(session.phase == .tracking, "probe and tracker agree on where it is: it has not moved")

        clock.value = 1
        listed.value[0].bounds.origin.y += 40
        session.mouseDragged(at: CGPoint(x: 500, y: 982 + 850))
        session.mouseDragged(at: leftZone)
        session.mouseUp(at: leftZone)

        let leftHalfOfTheUpperScreen = CGRect(x: -204, y: -1055, width: 960, height: 1055)
        #expect(moves.value == [leftHalfOfTheUpperScreen], "the screen it came from, not the one with the notch")

        // The restore key acts on the focused window, numbered from the
        // window server's list as the drag's was: the same window, 31.
        coordinator.perform(.restore, on: DraggedWindow(id: 7, frame: leftHalfOfTheUpperScreen, windowID: 31))
        #expect(moves.value.last == CGRect(x: 100, y: -900, width: 800, height: 600),
                "where the drag picked it up — not 40 pt along it — in the space Accessibility moves it in")
    }
}
