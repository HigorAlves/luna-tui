import Testing
import Foundation
import CoreGraphics
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// The drag and the keyboard must be two doors into one room. These tests pin
/// that they produce byte-identical frames, and that the keyboard path reports
/// why nothing happened instead of failing silently — a shortcut that does
/// nothing with no explanation is the worst failure mode this feature has.
@MainActor
@Suite(.serialized)
struct SnapCoordinatorTests {

    private let screen = CGRect(x: 0, y: 25, width: 1512, height: 920)

    private func make(focused: DraggedWindow? = DraggedWindow(id: 1, frame: CGRect(x: 10, y: 30, width: 400, height: 300)),
                      fails: String? = nil)
    -> (SnapCoordinator, Box<[CGRect]>) {
        let moves = Box<[CGRect]>([])
        let controller = SnapController(
            mover: { _, target in
                if let fails { return .failure(SnapController.MoveError(fails)) }
                moves.value.append(target)
                return .success(target)
            },
            displays: { [self.screen] }
        )
        return (SnapCoordinator(controller: controller, focusedWindow: { focused }), moves)
    }

    // MARK: - One path

    @Test func theDragAndTheKeyboardProduceTheSameFrame() {
        let window = DraggedWindow(id: 1, frame: CGRect(x: 10, y: 30, width: 400, height: 300))

        let (viaKeyboard, keyMoves) = make(focused: window)
        viaKeyboard.performOnFocusedWindow(.left)

        let (viaDrag, dragMoves) = make(focused: nil)
        viaDrag.handleDrop(.left, window: window)

        #expect(keyMoves.value == dragMoves.value, "the same zone must tile the same way either way")
        #expect(keyMoves.value.first == CGRect(x: 0, y: 25, width: 756, height: 920))
    }

    @Test func everyPaletteZoneBehavesIdenticallyThroughBothDoors() {
        let window = DraggedWindow(id: 1, frame: CGRect(x: 10, y: 30, width: 400, height: 300))
        let zones = PaletteSlots.default.resolved(layouts: []).flatMap(\.zones).compactMap(\.id)
        #expect(Set(zones).count == 18, "the eight cards hold all eighteen sizes")
        for id in Set(zones) {
            let (k, km) = make(focused: window)
            k.performOnFocusedWindow(id)
            let (d, dm) = make(focused: nil)
            d.handleDrop(id, window: window)
            #expect(km.value == dm.value, "\(id.rawValue) diverges between drag and keyboard")
        }
    }

    // MARK: - A layout's own shortcut

    /// Review: A the left quarter, B the rest.
    private let review = SnapLayout(name: "Review",
                                    zones: [.init(col: 0, row: 0, cols: 6, rows: 12), .init(col: 6, row: 0, cols: 18, rows: 12)],
                                    shortcut: KeyboardShortcut(keyCode: 15, modifiers: [.control, .option]))
    private let zoneA = CGRect(x: 0, y: 25, width: 378, height: 920)
    private let zoneB = CGRect(x: 378, y: 25, width: 1134, height: 920)

    /// A coordinator whose focused window goes where the mover puts it, as a real one does.
    private func following(_ start: CGRect = CGRect(x: 10, y: 30, width: 400, height: 300))
    -> (SnapCoordinator, Box<DraggedWindow?>, Box<[CGRect]>) {
        let window = Box<DraggedWindow?>(DraggedWindow(id: 1, frame: start))
        let moves = Box<[CGRect]>([])
        let controller = SnapController(
            mover: { _, target in
                moves.value.append(target)
                window.value?.frame = target
                return .success(target)
            },
            displays: { [self.screen] })
        return (SnapCoordinator(controller: controller, focusedWindow: { window.value }), window, moves)
    }

    /// The first press puts the window on A; pressed again while it sits
    /// there, B; again, A — the zones in a ring.
    @Test func aLayoutsShortcutCyclesItsZones() {
        let (c, _, moves) = following()
        c.layouts = { [self.review] }
        for _ in 0..<3 { c.handle(.layout(review.id)) }
        #expect(moves.value == [zoneA, zoneB, zoneA])
    }

    /// Moved since, by hand or by another key, the window starts over at A.
    @Test func aLayoutsShortcutStartsOverOnceTheWindowHasMoved() {
        let (c, window, moves) = following()
        c.layouts = { [self.review] }
        c.handle(.layout(review.id))
        window.value?.frame = CGRect(x: 200, y: 100, width: 500, height: 400)
        c.handle(.layout(review.id))
        #expect(moves.value == [zoneA, zoneA])
        // Another key in between starts the ring over too.
        c.handle(.command(.right))
        c.handle(.layout(review.id))
        #expect(moves.value.last == zoneA)
    }

    @Test func aLayoutThatIsGoneMovesNothing() {
        let (c, _, moves) = following()
        let routed = Box(0)
        c.onPalette = { routed.value += 1 }
        c.onDesk = { _ in routed.value += 1 }
        c.layouts = { [] }
        c.handle(.layout(review.id))
        c.handle(.layout(UUID()))
        #expect(moves.value.isEmpty)
        #expect(routed.value == 0, "a layout key opens neither the palette nor a desk")
    }

    @Test func aLayoutsShortcutWithNothingFocusedSaysSo() {
        let (c, window, moves) = following()
        window.value = nil
        c.layouts = { [self.review] }
        c.handle(.layout(review.id))
        #expect(moves.value.isEmpty)
        #expect(c.lastFailure == "No window to snap")
    }

    // MARK: - The keyboard path

    @Test func aShortcutTilesWhateverIsFocused() {
        let (c, moves) = make()
        let focused = DraggedWindow(id: 1, frame: CGRect(x: 10, y: 30, width: 400, height: 300))
        #expect(c.perform(.maximize, on: focused).landing?.rect == screen)
        #expect(moves.value.last == screen)
    }

    @Test func aShortcutWithNothingFocusedSaysSoRatherThanDoingNothing() {
        let (c, moves) = make(focused: nil)
        #expect(c.performOnFocusedWindow(.left) == .noWindow)
        #expect(c.lastFailure == "No window to snap")
        #expect(moves.value.isEmpty)
    }

    @Test func aRefusalIsCarriedThroughInWordsTheUICanShow() {
        let (c, _) = make(fails: "Finder refused to resize")
        #expect(c.performOnFocusedWindow(.left) == .refused("Finder refused to resize"))
        #expect(c.lastFailure == "Finder refused to resize")
    }

    @Test func aSuccessClearsAStaleFailure() {
        let failing = Box(true)
        let controller = SnapController(
            mover: { _, target in
                failing.value ? .failure(SnapController.MoveError("something went wrong")) : .success(target)
            },
            displays: { [self.screen] })
        let c = SnapCoordinator(controller: controller, focusedWindow: { DraggedWindow(id: 1, frame: CGRect(x: 10, y: 30, width: 400, height: 300)) })
        c.performOnFocusedWindow(.left)
        #expect(c.lastFailure != nil)

        failing.value = false
        c.performOnFocusedWindow(.left)
        #expect(c.lastFailure == nil)
    }

    @Test func restoringAnUntouchedWindowIsNotReportedAsAFailure() {
        // Pressing restore on a window that was never snapped is a no-op, not an
        // error worth putting on screen.
        let (c, _) = make()
        #expect(c.performOnFocusedWindow(.restore) == .nothingToRestore)
        #expect(c.lastFailure == nil)
    }

    // MARK: - Restore through the keyboard

    @Test func restoreThroughTheKeyboardReturnsTheOriginalFrame() {
        let original = CGRect(x: 10, y: 30, width: 400, height: 300)
        let (c, moves) = make(focused: DraggedWindow(id: 1, frame: original))
        c.performOnFocusedWindow(.left)
        c.performOnFocusedWindow(.restore)
        #expect(moves.value.last == original)
    }

    // MARK: - Commands that are not a move

    /// A laptop and a display to its right, y-down, with a mover that only
    /// records: the coordinator's routes, without a window anywhere.
    private let laptop = CGRect(x: 0, y: 25, width: 1512, height: 920)
    private let external = CGRect(x: 1512, y: 0, width: 1920, height: 1080)

    private func makeTwo(focused: DraggedWindow? = DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400)))
    -> (SnapCoordinator, Box<[CGRect]>) {
        let moves = Box<[CGRect]>([])
        let controller = SnapController(
            mover: { _, target in moves.value.append(target); return .success(target) },
            displays: { [self.laptop, self.external] }
        )
        return (SnapCoordinator(controller: controller, focusedWindow: { focused }), moves)
    }

    @Test func thePaletteKeyOpensThePaletteAndMovesNothing() {
        let (c, moves) = makeTwo()
        let opened = Box(0)
        c.onPalette = { opened.value += 1 }
        #expect(c.performOnFocusedWindow(.palette) == .handedOff)
        #expect(opened.value == 1)
        #expect(moves.value.isEmpty)
    }

    @Test func thePaletteOpensWithNothingFocused() {
        let (c, _) = makeTwo(focused: nil)
        let opened = Box(0)
        c.onPalette = { opened.value += 1 }
        c.performOnFocusedWindow(.palette)
        #expect(opened.value == 1, "the palette finds its own window, and its Desks side needs none")
        #expect(c.lastFailure == nil)
    }

    @Test func parkHandsOverTheFocusedWindow() {
        let window = DraggedWindow(id: 9, frame: CGRect(x: 40, y: 60, width: 500, height: 400))
        let (c, moves) = makeTwo(focused: window)
        let parked = Box<[DraggedWindow]>([])
        c.onPark = { parked.value.append($0) }
        #expect(c.performOnFocusedWindow(.park) == .handedOff)
        #expect(parked.value == [window])
        #expect(moves.value.isEmpty)
    }

    @Test func parkWithNothingFocusedSaysSo() {
        let (c, _) = makeTwo(focused: nil)
        let parked = Box(0)
        c.onPark = { _ in parked.value += 1 }
        #expect(c.performOnFocusedWindow(.park) == .noWindow)
        #expect(parked.value == 0)
        #expect(c.lastFailure == "No window to snap")
    }

    @Test func eachDeskKeyPutsBackItsOwnDesk() {
        let (c, moves) = makeTwo(focused: nil)
        let desks = Box<[Int]>([])
        c.onDesk = { desks.value.append($0) }
        for id in [SnapCommand.ID.desk1, .desk3, .desk9] {
            #expect(c.performOnFocusedWindow(id) == .handedOff)
        }
        #expect(desks.value == [1, 3, 9])
        #expect(moves.value.isEmpty)
    }

    // MARK: - Without Accessibility

    /// A key pressed before Accessibility is granted says what is missing,
    /// rather than doing nothing: the island is asked to show it.
    @Test func withoutThePermissionAKeyAsksForItAndMovesNothing() {
        let (c, moves) = make()
        let asked = Box(0)
        c.permitted = { false }
        c.onNeedsPermission = { asked.value += 1 }
        #expect(c.performOnFocusedWindow(.left) == .notPermitted)
        #expect(moves.value.isEmpty)
        #expect(asked.value == 1)
        #expect(c.lastFailure == "Luna needs Accessibility permission to move windows")
    }

    /// Every way in asks — a size, a layout, the palette, parking, a desk, a
    /// drop, a desk's or Fill's rect — and none is handed on to move anything.
    @Test func withoutThePermissionEveryWayInAsksForIt() {
        let (c, moves) = makeTwo()
        let asked = Box(0), handedOn = Box(0)
        c.permitted = { false }
        c.onNeedsPermission = { asked.value += 1 }
        c.onPalette = { handedOn.value += 1 }
        c.onPark = { _ in handedOn.value += 1 }
        c.onDesk = { _ in handedOn.value += 1 }
        for hotkey in [SnapHotkey.command(.left), .command(.palette), .command(.park), .command(.desk1), .layout(UUID())] {
            c.handle(hotkey)
        }
        let window = DraggedWindow(id: 3, frame: CGRect(x: 40, y: 60, width: 500, height: 400))
        #expect(c.handleDrop(.left, window: window) == .notPermitted)
        #expect(c.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window) == .notPermitted)
        #expect(c.apply(rect: CGRect(x: 0, y: 0, width: 600, height: 600), to: window) == .notPermitted)
        #expect(asked.value == 8)
        #expect(handedOn.value == 0)
        #expect(moves.value.isEmpty)
    }

    @Test func withThePermissionNothingAsks() {
        let (c, moves) = make()
        let asked = Box(0)
        c.onNeedsPermission = { asked.value += 1 }
        #expect(c.performOnFocusedWindow(.left) != .notPermitted)
        #expect(moves.value.count == 1)
        #expect(asked.value == 0)
    }

    @Test func aRouteNobodyHasTakenYetDoesNothing() {
        let (c, moves) = makeTwo()
        #expect(c.performOnFocusedWindow(.palette) == .handedOff)
        #expect(c.performOnFocusedWindow(.desk2) == .handedOff)
        #expect(moves.value.isEmpty)
        #expect(c.lastFailure == nil)
    }

    // MARK: - Hotkeys

    @Test func aCommandHotkeyActsOnTheFocusedWindow() {
        let (c, moves) = makeTwo()
        c.handle(.command(.left))
        #expect(moves.value == [CGRect(x: 0, y: 25, width: 756, height: 920)])
    }

    @Test func theNewMovesHaveARouteFromTheirHotkeys() {
        let (c, moves) = makeTwo(focused: DraggedWindow(id: 1, frame: CGRect(x: 756, y: 25, width: 756, height: 920)))
        c.handle(.command(.nextDisplay))
        #expect(moves.value.last == CGRect(x: 2472, y: 0, width: 960, height: 1080))
        c.handle(.command(.undo))
        #expect(moves.value.last == CGRect(x: 756, y: 25, width: 756, height: 920))
    }

    // MARK: - After a grid apply

    @Test func aGridApplyIsAnnouncedWithTheWindowWhereItLanded() throws {
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        let (c, _) = makeTwo(focused: DraggedWindow(id: 4, frame: start, windowID: 77))
        let seen = Box<[(DraggedWindow, GridFrame, Int)]>([])
        c.onApplied = { seen.value.append(($0, $1, $2)) }
        c.performOnFocusedWindow(.left)
        let landed = try #require(seen.value.first)
        #expect(seen.value.count == 1)
        #expect(landed.0 == DraggedWindow(id: 4, frame: CGRect(x: 0, y: 25, width: 756, height: 920), windowID: 77),
                "the same window, at the frame it landed on: what Fill the rest works from")
        #expect(landed.1 == GridFrame(col: 0, row: 0, cols: 12, rows: 12))
        #expect(landed.2 == 0)
    }

    @Test func aFrameAppliedOnTheOtherDisplayIsAnnouncedThere() {
        let (c, moves) = makeTwo()
        let screens = Box<[Int]>([])
        c.onApplied = { _, _, screen in screens.value.append(screen) }
        let window = DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400))
        c.apply(frame: GridFrame(col: 16, row: 0, cols: 8, rows: 12), to: window, display: 1)
        // The external display's right third: 640 of its 1920.
        #expect(moves.value == [CGRect(x: 2792, y: 0, width: 640, height: 1080)])
        #expect(screens.value == [1])
    }

    @Test func movesThatAreNotAGridFrameAreNotAnnounced() {
        let (c, _) = makeTwo(focused: DraggedWindow(id: 1, frame: CGRect(x: 756, y: 25, width: 756, height: 920)))
        let seen = Box(0)
        c.onApplied = { _, _, _ in seen.value += 1 }
        c.performOnFocusedWindow(.nextDisplay)
        c.performOnFocusedWindow(.larger)
        c.performOnFocusedWindow(.undo)
        c.apply(rect: CGRect(x: 100, y: 100, width: 400, height: 300),
                to: DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400)))
        #expect(seen.value == 0)
    }

    @Test func aDropOnAZoneIsThatFrameAndNeverACycle() {
        // The palette's left zone is the left half however often it is used.
        let (c, moves) = makeTwo()
        let half = CGRect(x: 0, y: 25, width: 756, height: 920)
        c.handleDrop(.left, window: DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400)))
        c.handleDrop(.left, window: DraggedWindow(id: 1, frame: half))
        #expect(moves.value == [half, half])
    }

    // MARK: - What is not a failure

    @Test func nothingToUndoAndOneDisplayAreNotFailures() {
        let moves = Box<[CGRect]>([])
        let controller = SnapController(mover: { _, t in moves.value.append(t); return .success(t) },
                                        displays: { [self.laptop] })
        let c = SnapCoordinator(controller: controller,
                                focusedWindow: { DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400)) })
        #expect(c.performOnFocusedWindow(.undo) == .nothingToUndo)
        #expect(c.lastFailure == nil)
        #expect(c.performOnFocusedWindow(.nextDisplay) == .noOtherDisplay)
        #expect(c.lastFailure == nil)
        #expect(moves.value.isEmpty)
    }
    // MARK: - An Ask group's undo

    /// While a group Luna moved for an Ask is live, ⌃⌥Z puts the group back:
    /// the per-window undo is not run.
    @Test func undoGoesToALiveAskGroupFirst() {
        let (c, moves) = make()
        c.performOnFocusedWindow(.left)
        moves.value = []
        var asked = 0
        c.onUndo = { asked += 1; return true }
        #expect(c.performOnFocusedWindow(.undo) == .handedOff)
        #expect(asked == 1)
        #expect(moves.value.isEmpty, "the window's own undo did not run")
    }

    @Test func withNoAskGroupUndoIsTheWindowsOwn() {
        for onUndo in [nil, { false }] as [(@MainActor () -> Bool)?] {
            let (c, moves) = make()
            c.performOnFocusedWindow(.left)
            moves.value = []
            c.onUndo = onUndo
            #expect(c.performOnFocusedWindow(.undo) != .handedOff)
            #expect(moves.value.count == 1, "the window went back")
        }
    }

    /// Every applied move is heard, so another snap ends an Ask group's undo.
    @Test func everyAppliedMoveIsHeard() {
        let (c, _) = make()
        var heard = 0
        c.onMoved = { heard += 1 }
        c.performOnFocusedWindow(.left)
        c.apply(rect: CGRect(x: 100, y: 100, width: 400, height: 300),
                to: DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400)))
        #expect(heard == 2)
        let (failing, _) = make(fails: "no")
        failing.onMoved = { heard += 1 }
        failing.performOnFocusedWindow(.left)
        #expect(heard == 2, "a refused move moved nothing")
    }
}
