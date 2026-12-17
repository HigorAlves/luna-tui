import Testing
import LunaDesign
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The drag lifecycle, driven by injected events so the whole thing is tested
/// without a real drag. A dragged window owns the mouse, so in production these
/// events come from the global NSEvent monitors and the 60 Hz poll — never from
/// SwiftUI hit-testing, which would never fire.
///
/// The palette is hit-tested with the geometry it is drawn from, so a point
/// here is a point on a card, the grid, a display chip or the rail, put on
/// screen the way the island puts it.
@MainActor
@Suite(.serialized)
struct SnapSessionTests {

    /// The open island, y-up as AppKit has it: 640 × 248, its top at 948.
    private let island = CGRect(x: 400, y: 700, width: IslandConst.expandedWidth, height: 248)

    /// An island-local point (y-down from its top-left) on screen.
    private func at(_ local: CGPoint) -> CGPoint {
        CGPoint(x: island.minX + local.x, y: island.maxY - local.y)
    }

    private func centre(_ r: CGRect) -> CGPoint { at(CGPoint(x: r.midX, y: r.midY)) }

    /// A probe that reports one window whose frame the test moves by hand.
    final class FakeWindow {
        var frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        var id = 42
        func move(by d: CGPoint) { frame.origin.x += d.x; frame.origin.y += d.y }
    }

    private let leftHalf = GridFrame(col: 0, row: 0, cols: 12, rows: 12)
    private let rightHalf = GridFrame(col: 12, row: 0, cols: 12, rows: 12)
    /// The halves card is slot 0: its left and right zones.
    private var leftZone: CGPoint { centre(SnapPaletteGeometry.zoneRect(card: 0, frame: leftHalf)) }
    private var rightZone: CGPoint { centre(SnapPaletteGeometry.zoneRect(card: 0, frame: rightHalf)) }
    /// In the island, over the header's name: nothing to drop on.
    private var inNotch: CGPoint { at(CGPoint(x: 300, y: 30)) }
    private let outside = CGPoint(x: 300, y: 500)

    private func makeSession(cards: [PaletteCard] = PaletteSlots.default.resolved(layouts: []),
                             displays: Int = 1,
                             shift: Box<Bool> = Box(false),
                             clock: Box<TimeInterval> = Box(0))
    -> (SnapSession, FakeWindow, Box<[SnapSession.Release]>) {
        let win = FakeWindow()
        let released = Box<[SnapSession.Release]>([])
        let session = SnapSession(
            probe: { _ in DraggedWindow(id: win.id, frame: win.frame) },
            track: { _ in win.frame },
            notchRect: { self.island },
            cards: { cards },
            displays: { displays },
            shiftDown: { shift.value },
            now: { clock.value }
        )
        session.onRelease = { release, _ in released.value.append(release) }
        return (session, win, released)
    }

    /// Picks the window up and drags it far enough to arm.
    private func arm(_ s: SnapSession, _ win: FakeWindow) {
        s.mouseDown(at: outside)
        win.move(by: CGPoint(x: 20, y: 0))
        s.mouseDragged(at: CGPoint(x: 320, y: 500))
    }

    // MARK: - Arming

    @Test func aFreshSessionIsIdle() {
        let (s, _, _) = makeSession()
        #expect(s.phase == .idle)
        #expect(s.isPresenting == false)
    }

    @Test func movingThePointerAloneNeverArmsADrag() {
        // The whole point: the cursor crossing the notch must not open a palette
        // unless a window is actually being dragged.
        let (s, _, _) = makeSession()
        s.mouseDown(at: outside)
        s.mouseDragged(at: CGPoint(x: 400, y: 400))
        s.mouseDragged(at: inNotch)
        #expect(s.phase == .tracking, "no window moved, so there is no drag")
        #expect(s.isPresenting == false)
    }

    @Test func aWindowActuallyMovingIsWhatArmsTheDrag() {
        let (s, win, _) = makeSession()
        arm(s, win)
        #expect(s.phase == .armed)
    }

    @Test func aTinyJitterDoesNotCountAsADrag() {
        let (s, win, _) = makeSession()
        s.mouseDown(at: outside)
        win.move(by: CGPoint(x: 1, y: 1))
        s.mouseDragged(at: CGPoint(x: 301, y: 501))
        #expect(s.phase == .tracking, "a pixel of slop is not a drag")
    }

    @Test func aDragThatStartsWithNoWindowUnderTheCursorNeverArms() {
        let s = SnapSession(probe: { _ in nil }, track: { _ in nil }, notchRect: { self.island })
        s.mouseDown(at: outside)
        s.mouseDragged(at: inNotch)
        #expect(s.phase == .idle)
    }

    // MARK: - Presenting

    @Test func reachingTheNotchWhileArmedOpensThePalette() {
        let (s, win, _) = makeSession()
        arm(s, win)
        #expect(s.phase == .armed)
        s.mouseDragged(at: inNotch)
        #expect(s.phase == .presenting)
        #expect(s.isPresenting)
    }

    @Test func leavingTheNotchBeforeReleaseClosesThePaletteAgain() {
        let (s, win, _) = makeSession()
        arm(s, win)
        s.mouseDragged(at: inNotch)
        #expect(s.isPresenting)
        s.mouseDragged(at: outside)
        #expect(s.phase == .armed, "the palette closes but the drag is still live")
        #expect(s.isPresenting == false)
        #expect(s.hovered == nil)
    }

    // MARK: - Hover

    @Test func theHoveredTargetFollowsTheCursorAcrossTheCards() {
        let (s, win, _) = makeSession()
        arm(s, win)
        s.mouseDragged(at: leftZone)
        #expect(s.hovered == .zone(card: 0, id: .left, frame: leftHalf))
        s.mouseDragged(at: rightZone)
        #expect(s.hovered == .zone(card: 0, id: .right, frame: rightHalf))
        s.mouseDragged(at: inNotch)
        #expect(s.hovered == nil, "the header is not a target")
    }

    @Test func theGapBetweenTwoZonesIsNotAZone() {
        let (s, win, _) = makeSession()
        arm(s, win)
        let l = SnapPaletteGeometry.zoneRect(card: 0, frame: leftHalf)
        let r = SnapPaletteGeometry.zoneRect(card: 0, frame: rightHalf)
        s.mouseDragged(at: at(CGPoint(x: (l.maxX + r.minX) / 2, y: l.midY)))
        #expect(s.isPresenting)
        #expect(s.hovered == nil)
    }

    @Test func thereIsNoHoveredTargetWhileTheDragIsStillOutsideTheNotch() {
        let (s, win, _) = makeSession()
        arm(s, win)
        #expect(s.hovered == nil, "a zone hit outside the palette is meaningless")
    }

    @Test func aCardOfTheUsersOwnIsHitByItsZones() {
        // A layout of two stacked zones in slot 0, in place of the halves.
        let top = GridFrame(col: 0, row: 0, cols: 24, rows: 4)
        let rest = GridFrame(col: 0, row: 4, cols: 24, rows: 8)
        let mine = SnapLayout(name: "Stack", zones: [top, rest])
        var slots = PaletteSlots.default
        slots.slots[0] = .custom(mine.id)
        let (s, win, released) = makeSession(cards: slots.resolved(layouts: [mine]))
        arm(s, win)
        let point = centre(SnapPaletteGeometry.zoneRect(card: 0, frame: rest))
        s.mouseDragged(at: point)
        #expect(s.hovered == .zone(card: 0, id: nil, frame: rest))
        s.mouseUp(at: point)
        #expect(released.value == [.frame(rest, display: nil)])
    }

    // MARK: - Release

    @Test func releasingOverAZoneAppliesItsFrame() {
        let (s, win, released) = makeSession()
        arm(s, win)
        s.mouseDragged(at: leftZone)
        s.mouseUp(at: leftZone)
        #expect(released.value == [.frame(leftHalf, display: nil)])
        #expect(s.phase == .idle)
    }

    @Test func releasingOutsideAnyZoneLeavesTheWindowWhereItWasDropped() {
        let (s, win, released) = makeSession()
        arm(s, win)
        s.mouseDragged(at: inNotch)
        s.mouseUp(at: inNotch)
        #expect(released.value.isEmpty, "no zone means no snap, not a default snap")
        #expect(s.phase == .idle)
    }

    @Test func releasingAwayFromTheNotchAppliesNothing() {
        let (s, win, released) = makeSession()
        arm(s, win)
        s.mouseUp(at: outside)
        #expect(released.value.isEmpty)
        #expect(s.phase == .idle)
    }

    @Test func theReleasePointDecidesNotTheLastHover() {
        let (s, win, released) = makeSession()
        arm(s, win)
        s.mouseDragged(at: leftZone)
        s.mouseUp(at: rightZone)
        #expect(released.value == [.frame(rightHalf, display: nil)])
    }

    @Test func everyReleaseReturnsToIdleSoTheNextDragStartsClean() {
        let (s, win, released) = makeSession()
        for _ in 0..<3 {
            arm(s, win)
            s.mouseDragged(at: leftZone)
            s.mouseUp(at: leftZone)
            #expect(s.phase == .idle)
            #expect(s.hovered == nil)
        }
        #expect(released.value.count == 3)
    }

    @Test func cancelAbandonsTheDragWithoutApplying() {
        let (s, win, released) = makeSession()
        arm(s, win)
        s.mouseDragged(at: leftZone)
        s.cancel()
        #expect(s.phase == .idle)
        #expect(released.value.isEmpty)
    }

    @Test func releasingOnTheBuddyParksTheWindow() {
        let (s, win, released) = makeSession()
        arm(s, win)
        s.mouseDragged(at: at(SnapPaletteGeometry.parkCentre))
        #expect(s.hovered == .park)
        s.mouseUp(at: at(SnapPaletteGeometry.parkCentre))
        #expect(released.value == [.park])
    }

    // MARK: - ⇧ and the grid

    @Test func holdingShiftShowsTheGridAnchoredAtTheCellUnderThePointer() {
        let shift = Box(false)
        let (s, win, _) = makeSession(shift: shift)
        arm(s, win)
        s.mouseDragged(at: leftZone)
        #expect(s.showsGrid == false)
        shift.value = true
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 2, row: 1))))
        #expect(s.showsGrid)
        #expect(s.hovered == .grid(col: 2, row: 1))
        // One cell is two columns and two rows of the 24 × 12 grid.
        #expect(s.gridSelection == GridFrame(col: 4, row: 2, cols: 2, rows: 2))
    }

    @Test func movingWithShiftHeldSweepsFromTheAnchor() {
        let shift = Box(true)
        let (s, win, _) = makeSession(shift: shift)
        arm(s, win)
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 2, row: 1))))
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 5, row: 3))))
        #expect(s.gridSelection == GridFrame(col: 4, row: 2, cols: 8, rows: 6))
        // Back past the anchor: the sweep turns round it.
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 0, row: 0))))
        #expect(s.gridSelection == GridFrame(col: 0, row: 0, cols: 6, rows: 4))
    }

    @Test func shiftFirstSeenOffTheGridAnchorsAtTheFirstCellReached() {
        let shift = Box(true)
        let (s, win, _) = makeSession(shift: shift)
        arm(s, win)
        s.mouseDragged(at: inNotch)
        #expect(s.showsGrid)
        #expect(s.gridSelection == nil)
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 7, row: 4))))
        #expect(s.gridSelection == GridFrame(col: 14, row: 8, cols: 2, rows: 2))
    }

    @Test func releasingOverTheGridAppliesTheSelection() {
        let shift = Box(true)
        let (s, win, released) = makeSession(shift: shift)
        arm(s, win)
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 2, row: 1))))
        let end = centre(SnapPaletteGeometry.cellRect(GridCell(col: 5, row: 3)))
        s.mouseDragged(at: end)
        s.mouseUp(at: end)
        #expect(released.value == [.frame(GridFrame(col: 4, row: 2, cols: 8, rows: 6), display: nil)])
    }

    @Test func lettingGoOfShiftGoesBackToTheCards() {
        let shift = Box(true)
        let (s, win, _) = makeSession(shift: shift)
        arm(s, win)
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 2, row: 1))))
        shift.value = false
        s.mouseDragged(at: leftZone)
        #expect(s.showsGrid == false)
        #expect(s.gridSelection == nil)
        #expect(s.hovered == .zone(card: 0, id: .left, frame: leftHalf))
        // ⇧ again starts a new sweep where the pointer is now.
        shift.value = true
        s.mouseDragged(at: centre(SnapPaletteGeometry.cellRect(GridCell(col: 9, row: 5))))
        #expect(s.gridSelection == GridFrame(col: 18, row: 10, cols: 2, rows: 2))
    }

    // MARK: - Displays

    @Test func restingOnADisplayChipForAMomentTargetsThatDisplay() throws {
        let clock = Box<TimeInterval>(0)
        let (s, win, released) = makeSession(displays: 2, clock: clock)
        arm(s, win)
        let chip = centre(try #require(SnapPaletteGeometry.displayChip(1, of: 2)))
        clock.value = 10
        s.mouseDragged(at: chip)
        #expect(s.hovered == .display(1))
        clock.value = 10.39
        s.mouseDragged(at: chip)
        #expect(s.targetDisplay == nil, "not yet: passing over a chip is not choosing it")
        clock.value = 10.4
        s.mouseDragged(at: chip)
        #expect(s.targetDisplay == 1)
        // The zones now apply to that display.
        s.mouseDragged(at: leftZone)
        s.mouseUp(at: leftZone)
        #expect(released.value == [.frame(leftHalf, display: 1)])
    }

    @Test func leavingAChipStartsItsWaitAgain() throws {
        let clock = Box<TimeInterval>(0)
        let (s, win, _) = makeSession(displays: 2, clock: clock)
        arm(s, win)
        let chip = centre(try #require(SnapPaletteGeometry.displayChip(0, of: 2)))
        clock.value = 1
        s.mouseDragged(at: chip)
        clock.value = 1.25
        s.mouseDragged(at: leftZone)
        clock.value = 1.5
        s.mouseDragged(at: chip)
        #expect(s.targetDisplay == nil)
        clock.value = 1.875
        s.mouseDragged(at: chip)
        #expect(s.targetDisplay == nil, "0.875 s since the first visit, but only 0.375 s of this one")
        clock.value = 2
        s.mouseDragged(at: chip)
        #expect(s.targetDisplay == 0)
    }

    @Test func releasingOnAChipDoesNothing() throws {
        let (s, win, released) = makeSession(displays: 2)
        arm(s, win)
        let chip = centre(try #require(SnapPaletteGeometry.displayChip(1, of: 2)))
        s.mouseDragged(at: chip)
        s.mouseUp(at: chip)
        #expect(released.value.isEmpty)
    }

    @Test func withOneDisplayThereAreNoChips() throws {
        let (s, win, _) = makeSession(displays: 1)
        arm(s, win)
        // Where the second of two chips would be.
        s.mouseDragged(at: centre(try #require(SnapPaletteGeometry.displayChip(1, of: 2))))
        #expect(s.isPresenting)
        #expect(s.hovered == nil)
    }

    @Test func aNewDragForgetsTheDisplayTheLastOneChose() throws {
        let clock = Box<TimeInterval>(0)
        let (s, win, released) = makeSession(displays: 2, clock: clock)
        arm(s, win)
        let chip = centre(try #require(SnapPaletteGeometry.displayChip(1, of: 2)))
        s.mouseDragged(at: chip)
        clock.value = 1
        s.mouseDragged(at: chip)
        s.mouseUp(at: chip)
        arm(s, win)
        s.mouseDragged(at: leftZone)
        s.mouseUp(at: leftZone)
        #expect(released.value == [.frame(leftHalf, display: nil)])
    }

    // MARK: - The dragged window is fixed at mouse-down

    /// The bug this pins was only visible in use: dragging a window to the notch
    /// tiled nothing, because the cursor passes over the island on its way
    /// there. The probe reports whatever window is under the cursor, so the
    /// candidate was being overwritten with the window *behind* the island, and
    /// the drop applied to that instead.
    @Test func theDraggedWindowIsNotReplacedByWhateverIsUnderTheCursor() {
        let dragged = FakeWindow()
        dragged.id = 7
        let underTheIsland = DraggedWindow(id: 99, frame: CGRect(x: 0, y: 0, width: 99, height: 99))
        let seen = Box<[Int]>([])

        // The probe returns the dragged window at first, then a different window
        // once the cursor is up by the notch — exactly what happens on screen.
        let s = SnapSession(
            probe: { point in
                point.y > 600 ? underTheIsland : DraggedWindow(id: dragged.id, frame: dragged.frame)
            },
            track: { _ in dragged.frame },
            notchRect: { self.island }
        )
        s.onRelease = { _, w in seen.value.append(w.id) }

        s.mouseDown(at: outside)
        dragged.move(by: CGPoint(x: 20, y: 0))
        s.mouseDragged(at: CGPoint(x: 320, y: 500))
        #expect(s.phase == .armed)
        s.mouseDragged(at: leftZone)          // now over the island
        s.mouseUp(at: leftZone)

        #expect(seen.value == [7], "the drop must tile the window that was picked up, not the one behind the island")
    }

    @Test func aDragNeverArmsFromAWindowOtherThanTheOnePickedUp() {
        // Movement of some other window must not count as this drag moving.
        let picked = DraggedWindow(id: 1, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        var other = DraggedWindow(id: 2, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        var callCount = 0
        let s = SnapSession(
            probe: { _ in
                callCount += 1
                if callCount == 1 { return picked }
                other.frame.origin.x += 500      // a different window, moving a lot
                return other
            },
            track: { $0.frame },
            notchRect: { self.island }
        )
        s.mouseDown(at: outside)
        s.mouseDragged(at: CGPoint(x: 310, y: 500))
        #expect(s.phase == .tracking, "another window moving is not this drag")
    }

    @Test func theWindowHandedOverIsTheOneThatWasDragged() {
        let (s, win, _) = makeSession()
        win.id = 7
        let seen = Box<[DraggedWindow]>([])
        s.onRelease = { _, w in seen.value.append(w) }
        let pickedUpAt = win.frame
        arm(s, win)
        #expect(s.window?.id == 7, "what the footprint is drawn for")
        s.mouseDragged(at: leftZone)
        s.mouseUp(at: leftZone)
        #expect(seen.value == [DraggedWindow(id: 7, frame: pickedUpAt)])
        #expect(s.window == nil)
    }

    // MARK: - What a drag costs

    /// A session whose reads are counted and whose clock the test turns by hand.
    private func makeCountedSession()
    -> (SnapSession, FakeWindow, probes: Box<Int>, tracks: Box<Int>, clock: Box<TimeInterval>) {
        let win = FakeWindow()
        let probes = Box(0), tracks = Box(0), clock = Box<TimeInterval>(0)
        let session = SnapSession(
            probe: { _ in probes.value += 1; return DraggedWindow(id: win.id, frame: win.frame) },
            track: { _ in tracks.value += 1; return win.frame },
            notchRect: { self.island },
            now: { clock.value }
        )
        return (session, win, probes, tracks, clock)
    }

    /// The probe copies the window server's whole list. It used to run on every
    /// tick of every drag in any app — a second of selecting text was sixty
    /// copies on the main thread, for a drag that was never a window's.
    @Test func theWindowListIsReadOnceAtMouseDownAndNeverWhileTracking() {
        let (s, _, probes, tracks, clock) = makeCountedSession()
        s.mouseDown(at: outside)
        #expect(probes.value == 1)
        for tick in 1...60 {                       // one second of the 60 Hz loop
            clock.value = Double(tick) / 60
            s.mouseDragged(at: CGPoint(x: 300 + CGFloat(tick), y: 500))
        }
        #expect(probes.value == 1, "what is under the cursor is asked once, when the button goes down")
        #expect(tracks.value >= 1, "the picked window is still watched")
        #expect(tracks.value <= 11, "and asked for at most every tenth of a second, not every tick")
        #expect(s.phase == .tracking)
    }

    @Test func aWindowDragIsStillNoticedWithinATenthOfASecond() {
        let (s, win, _, _, clock) = makeCountedSession()
        s.mouseDown(at: outside)
        clock.value = 1.0 / 60
        s.mouseDragged(at: outside)                // the first look: nothing has moved yet
        #expect(s.phase == .tracking)
        win.move(by: CGPoint(x: 12, y: 0))
        clock.value = 2.0 / 60
        s.mouseDragged(at: CGPoint(x: 312, y: 500))
        #expect(s.phase == .tracking, "inside the tenth of a second the window is not asked for again")
        clock.value = 1.0 / 60 + 0.1
        s.mouseDragged(at: CGPoint(x: 312, y: 500))
        #expect(s.phase == .armed)
    }

    @Test func anArmedDragAsksForNothingMore() {
        let (s, win, probes, tracks, clock) = makeCountedSession()
        s.mouseDown(at: outside)
        win.move(by: CGPoint(x: 20, y: 0))
        s.mouseDragged(at: CGPoint(x: 320, y: 500))
        #expect(s.phase == .armed)
        let asked = tracks.value
        for tick in 1...120 {
            clock.value = Double(tick) / 60
            s.mouseDragged(at: tick.isMultiple(of: 2) ? inNotch : outside)
        }
        #expect(probes.value == 1)
        #expect(tracks.value == asked, "once it is a drag, where the window is no longer matters")
    }

    // MARK: - What a drag redraws

    /// How many times a view reading the session would be invalidated by `body`.
    private func invalidations(of s: SnapSession, during body: () -> Void) -> Int {
        let fired = Box(0)
        withObservationTracking {
            _ = s.phase
            _ = s.hovered
            _ = s.showsGrid
            _ = s.gridSelection
            _ = s.targetDisplay
        } onChange: {
            fired.value += 1
        }
        body()
        return fired.value
    }

    /// The palette reads the hovered target, and the loop feeds the session
    /// sixty times a second: writing the same target again redrew it on every
    /// tick.
    @Test func holdingTheCursorInOneZoneInvalidatesNothing() {
        let (s, win, _) = makeSession()
        arm(s, win)
        let zone = SnapPaletteGeometry.zoneRect(card: 0, frame: leftHalf)
        #expect(invalidations(of: s) { s.mouseDragged(at: centre(zone)) } == 1,
                "entering the zone is a change")
        #expect(invalidations(of: s) { s.mouseDragged(at: at(CGPoint(x: zone.midX + 3, y: zone.midY + 2))) } == 0,
                "moving inside the same zone is not")
        #expect(s.hovered == .zone(card: 0, id: .left, frame: leftHalf))
    }

    @Test func restingOnAGridCellWithShiftHeldInvalidatesNothing() {
        let (s, win, _) = makeSession(shift: Box(true))
        arm(s, win)
        let cell = centre(SnapPaletteGeometry.cellRect(GridCell(col: 3, row: 3)))
        s.mouseDragged(at: cell)
        #expect(invalidations(of: s) { s.mouseDragged(at: cell) } == 0)
    }

    @Test func anArmedDragAwayFromTheNotchInvalidatesNothing() {
        let (s, win, _) = makeSession()
        arm(s, win)
        #expect(s.phase == .armed)
        #expect(invalidations(of: s) { s.mouseDragged(at: CGPoint(x: 340, y: 480)) } == 0)
    }

    @Test func aClickThatPicksUpNothingInvalidatesNothing() {
        // Every click in every app that lands on no window resets the session.
        let s = SnapSession(probe: { _ in nil }, track: { _ in nil }, notchRect: { self.island })
        #expect(invalidations(of: s) { s.mouseDown(at: outside); s.mouseUp(at: outside) } == 0)
    }
}

/// Collects values out of escaping closures.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
