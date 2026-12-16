import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Apply and restore. The mover is injected, so a window is "moved" without the
/// Accessibility API and the tiling arithmetic is checked exactly.
@MainActor
@Suite(.serialized)
struct SnapControllerTests {

    private let screen = CGRect(x: 0, y: 25, width: 1512, height: 920)

    private func makeController(padding: CGFloat = 0,
                                fails: String? = nil) -> (SnapController, Box<[CGRect]>) {
        let moves = Box<[CGRect]>([])
        let c = SnapController(
            mover: { _, target in
                if let fails { return .failure(SnapController.MoveError(fails)) }
                moves.value.append(target)
                return .success(target)
            },
            displays: { [self.screen] },
            commands: { SnapCommand.defaults },
            padding: { padding }
        )
        return (c, moves)
    }

    private func window(_ frame: CGRect = CGRect(x: 300, y: 300, width: 500, height: 400)) -> DraggedWindow {
        DraggedWindow(id: 1, frame: frame)
    }

    // MARK: - Apply

    @Test func theLeftHalfLandsOnExactlyHalfTheScreen() {
        let (c, moves) = makeController()
        let outcome = c.apply(.left, to: window())
        #expect(outcome.landing?.rect == CGRect(x: 0, y: 25, width: 756, height: 920))
        #expect(moves.value == [CGRect(x: 0, y: 25, width: 756, height: 920)])
    }

    @Test func maximizeFillsTheUsableArea() {
        let (c, _) = makeController()
        #expect(c.apply(.maximize, to: window()).landing?.rect == screen)
    }

    @Test func theQuartersTileWithoutOverlapWhenAppliedInTurn() {
        let (c, moves) = makeController()
        for id in [SnapCommand.ID.topLeft, .topRight, .bottomLeft, .bottomRight] {
            c.apply(id, to: window())
        }
        let union = moves.value.dropFirst().reduce(moves.value[0]) { $0.union($1) }
        #expect(union == screen)
        #expect(moves.value[0].intersection(moves.value[1]).isEmpty)
    }

    @Test func paddingReachesTheAppliedFrame() {
        let (c, moves) = makeController(padding: 10)
        c.apply(.left, to: window())
        #expect(moves.value[0].minX == screen.minX + 10)
    }

    @Test func aWindowOnNoKnownScreenIsNotMoved() {
        let moves = Box<[CGRect]>([])
        let c = SnapController(mover: { _, t in moves.value.append(t); return .success(t) },
                               displays: { [] })
        #expect(c.apply(.left, to: window()) == .noWindow)
        #expect(moves.value.isEmpty, "a window with no screen must not be moved somewhere arbitrary")
    }

    @Test func aRefusalIsReportedWithItsReasonRatherThanSwallowed() {
        let (c, _) = makeController(fails: "Finder refused to resize")
        #expect(c.apply(.left, to: window()) == .refused("Finder refused to resize"))
    }

    // MARK: - Restore

    @Test func restoreReturnsTheWindowToItsPreSnapFrame() {
        let (c, moves) = makeController()
        let original = CGRect(x: 300, y: 300, width: 500, height: 400)
        c.apply(.left, to: window(original))
        c.apply(.restore, to: window(CGRect(x: 0, y: 25, width: 756, height: 920)))
        #expect(moves.value.last == original)
    }

    /// The rule that makes restore useful rather than an undo step.
    @Test func restoreGoesBackPastAWholeRunOfSnapsNotJustTheLastOne() {
        let (c, moves) = makeController()
        let original = CGRect(x: 300, y: 300, width: 500, height: 400)
        c.apply(.left, to: window(original))
        let afterLeft = moves.value.last!
        c.apply(.right, to: DraggedWindow(id: 1, frame: afterLeft))
        let afterRight = moves.value.last!
        c.apply(.topLeft, to: DraggedWindow(id: 1, frame: afterRight))

        c.apply(.restore, to: DraggedWindow(id: 1, frame: moves.value.last!))
        #expect(moves.value.last == original, "restore means original size, not undo one step")
    }

    @Test func restoringAWindowThatWasNeverSnappedIsANoOp() {
        let (c, moves) = makeController()
        #expect(c.apply(.restore, to: window()) == .nothingToRestore)
        #expect(moves.value.isEmpty)
    }

    @Test func restoringTwiceOnlyWorksOnce() {
        let (c, _) = makeController()
        c.apply(.left, to: window())
        _ = c.apply(.restore, to: window())
        #expect(c.apply(.restore, to: window()) == .nothingToRestore,
                "the memory is spent, so a second restore has nothing to replay")
    }

    @Test func eachWindowRemembersItsOwnOriginal() {
        let (c, moves) = makeController()
        let a = CGRect(x: 10, y: 30, width: 200, height: 200)
        let b = CGRect(x: 500, y: 300, width: 700, height: 500)
        c.apply(.left,  to: DraggedWindow(id: 1, frame: a))
        c.apply(.right, to: DraggedWindow(id: 2, frame: b))
        c.apply(.restore, to: DraggedWindow(id: 2, frame: .zero))
        #expect(moves.value.last == b)
        c.apply(.restore, to: DraggedWindow(id: 1, frame: .zero))
        #expect(moves.value.last == a)
    }

    // MARK: - Two windows of one app

    /// One app (pid 1), two windows the window server numbers 101 and 102.
    private let firstStart = CGRect(x: 100, y: 100, width: 500, height: 400)
    private let secondStart = CGRect(x: 700, y: 300, width: 600, height: 500)
    private func first(_ frame: CGRect) -> DraggedWindow { DraggedWindow(id: 1, frame: frame, windowID: 101) }
    private func second(_ frame: CGRect) -> DraggedWindow { DraggedWindow(id: 1, frame: frame, windowID: 102) }

    @Test func twoWindowsOfOneAppRestoreToTheirOwnOriginals() {
        let (c, moves) = makeController()
        c.apply(.left, to: first(firstStart))
        c.apply(.right, to: second(secondStart))
        c.apply(.restore, to: first(CGRect(x: 0, y: 25, width: 756, height: 920)))
        #expect(moves.value.last == firstStart)
        c.apply(.restore, to: second(CGRect(x: 756, y: 25, width: 756, height: 920)))
        #expect(moves.value.last == secondStart, "restoring the first left the second's original alone")
    }

    @Test func twoWindowsOfOneAppUndoTheirOwnMoves() {
        let (c, moves) = makeController()
        c.apply(.left, to: first(firstStart))
        c.apply(.right, to: second(secondStart))
        c.apply(.undo, to: first(CGRect(x: 0, y: 25, width: 756, height: 920)))
        #expect(moves.value.last == firstStart, "the first window's undo is its own move, not the second's")
        c.apply(.undo, to: second(CGRect(x: 756, y: 25, width: 756, height: 920)))
        #expect(moves.value.last == secondStart)
    }

    @Test func twoWindowsOfOneAppRepeatOnTheirOwn() {
        let (c, moves) = makeController()
        let half = CGRect(x: 0, y: 25, width: 756, height: 920)
        c.apply(.left, to: first(firstStart))
        c.apply(.left, to: second(half))
        #expect(moves.value == [half, half], "the second window was never pressed: its first press is the half")
    }

    // MARK: - Two displays

    /// A laptop on the left and a 1920 × 1080 display to its right, both y-down.
    private let laptop = CGRect(x: 0, y: 25, width: 1512, height: 920)
    private let external = CGRect(x: 1512, y: 0, width: 1920, height: 1080)

    private func makeTwoDisplays(behaviour: RepeatBehaviour = .cycleSizes,
                                 portrait: Bool = true,
                                 displays: [CGRect]? = nil) -> (SnapController, Box<[CGRect]>) {
        let moves = Box<[CGRect]>([])
        let screens = displays ?? [laptop, external]
        let c = SnapController(
            mover: { _, target in moves.value.append(target); return .success(target) },
            displays: { screens },
            repeatBehaviour: { behaviour },
            portraitThirds: { portrait }
        )
        return (c, moves)
    }

    // MARK: - The one apply path

    @Test func aCommandLandsWithItsGridFrameAndItsDisplay() {
        let (c, _) = makeTwoDisplays()
        let outcome = c.apply(.left, to: window())
        #expect(outcome == .applied(.init(rect: CGRect(x: 0, y: 25, width: 756, height: 920),
                                          frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12),
                                          screen: 0)))
    }

    @Test func aFrameLandsOnTheDisplayAskedFor() {
        let (c, moves) = makeTwoDisplays()
        let outcome = c.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window(), display: 1)
        // The left half of the external display: 960 of its 1920.
        #expect(moves.value == [CGRect(x: 1512, y: 0, width: 960, height: 1080)])
        #expect(outcome.landing?.screen == 1)
        #expect(outcome.landing?.frame == GridFrame(col: 0, row: 0, cols: 12, rows: 12))
    }

    @Test func aFrameWithNoDisplayLandsOnTheWindowsOwn() {
        let (c, moves) = makeTwoDisplays()
        let onExternal = CGRect(x: 2000, y: 200, width: 600, height: 400)
        c.apply(frame: GridFrame(col: 12, row: 0, cols: 12, rows: 12), to: window(onExternal))
        #expect(moves.value == [CGRect(x: 2472, y: 0, width: 960, height: 1080)])
    }

    @Test func aDisplayThatIsGoneFallsBackToTheWindowsOwn() {
        let (c, moves) = makeTwoDisplays()
        c.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window(), display: 4)
        #expect(moves.value == [CGRect(x: 0, y: 25, width: 756, height: 920)])
    }

    @Test func aRectLandsAsItIsWithNoGridFrame() {
        let (c, moves) = makeTwoDisplays()
        let there = CGRect(x: 1600, y: 100, width: 800, height: 600)
        let outcome = c.apply(rect: there, to: window())
        #expect(moves.value == [there])
        #expect(outcome == .applied(.init(rect: there, frame: nil, screen: 1)))
    }

    @Test func everyMoveCanBeUndone() {
        let (c, moves) = makeTwoDisplays()
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        c.apply(rect: CGRect(x: 1600, y: 100, width: 800, height: 600), to: window(start))
        c.apply(.undo, to: window(CGRect(x: 1600, y: 100, width: 800, height: 600)))
        #expect(moves.value.last == start)
    }

    @Test func aRectMoveStillRemembersTheOriginalForRestore() {
        let (c, moves) = makeTwoDisplays()
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        c.apply(rect: CGRect(x: 1600, y: 100, width: 800, height: 600), to: window(start))
        c.apply(.restore, to: window(CGRect(x: 1600, y: 100, width: 800, height: 600)))
        #expect(moves.value.last == start)
    }

    // MARK: - Portrait thirds

    /// 1080 × 1920 on its side: thirds of the width would be 360 pt slivers.
    private let portraitDisplay = CGRect(x: 0, y: 0, width: 1080, height: 1920)

    @Test func onAPortraitDisplayAThirdIsARow() {
        let (c, moves) = makeTwoDisplays(displays: [portraitDisplay])
        let outcome = c.apply(.leftThird, to: window())
        #expect(moves.value == [CGRect(x: 0, y: 0, width: 1080, height: 640)])
        #expect(outcome.landing?.frame == GridFrame(col: 0, row: 0, cols: 24, rows: 4))
    }

    @Test func withPortraitThirdsOffAThirdStaysAColumn() {
        let (c, moves) = makeTwoDisplays(portrait: false, displays: [portraitDisplay])
        c.apply(.leftThird, to: window())
        #expect(moves.value == [CGRect(x: 0, y: 0, width: 360, height: 1920)])
    }

    // MARK: - Displays

    @Test func nextDisplayKeepsTheWindowsShare() {
        let (c, moves) = makeTwoDisplays()
        // The laptop's right half...
        let outcome = c.apply(.nextDisplay, to: window(CGRect(x: 756, y: 25, width: 756, height: 920)))
        // ...is the external display's right half.
        #expect(moves.value == [CGRect(x: 2472, y: 0, width: 960, height: 1080)])
        #expect(outcome.landing?.screen == 1)
        #expect(outcome.landing?.frame == nil)
    }

    @Test func previousDisplayWrapsRound() {
        let (c, moves) = makeTwoDisplays()
        c.apply(.previousDisplay, to: window(CGRect(x: 0, y: 25, width: 756, height: 920)))
        #expect(moves.value == [CGRect(x: 1512, y: 0, width: 960, height: 1080)])
    }

    @Test func aDisplayMoveWithOneDisplayDoesNothing() {
        let (c, moves) = makeController()
        #expect(c.apply(.nextDisplay, to: window()) == .noOtherDisplay)
        #expect(c.apply(.previousDisplay, to: window()) == .noOtherDisplay)
        #expect(moves.value.isEmpty)
    }

    // MARK: - Larger and smaller

    /// 2400 × 1200 so a step is 100 both ways.
    private let wide = CGRect(x: 0, y: 0, width: 2400, height: 1200)

    @Test func largerGrowsEveryEdgeOneStep() {
        let (c, moves) = makeTwoDisplays(displays: [wide])
        c.apply(.larger, to: window(CGRect(x: 700, y: 300, width: 1000, height: 600)))
        #expect(moves.value == [CGRect(x: 600, y: 200, width: 1200, height: 800)])
    }

    @Test func smallerShrinksEveryEdgeOneStep() {
        let (c, moves) = makeTwoDisplays(displays: [wide])
        c.apply(.smaller, to: window(CGRect(x: 700, y: 300, width: 1000, height: 600)))
        #expect(moves.value == [CGRect(x: 800, y: 400, width: 800, height: 400)])
    }

    // MARK: - Undo

    @Test func undoWalksBackOneMoveAtATime() {
        let (c, moves) = makeController()
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        let leftHalf = CGRect(x: 0, y: 25, width: 756, height: 920)
        let rightHalf = CGRect(x: 756, y: 25, width: 756, height: 920)
        c.apply(.left, to: window(start))
        c.apply(.right, to: window(leftHalf))
        c.apply(.undo, to: window(rightHalf))
        #expect(moves.value.last == leftHalf)
        c.apply(.undo, to: window(leftHalf))
        #expect(moves.value.last == start, "undo does not push itself: the second goes one further back")
        #expect(c.apply(.undo, to: window(start)) == .nothingToUndo)
    }

    @Test func undoWithNothingMovedIsNothingToUndo() {
        let (c, moves) = makeController()
        #expect(c.apply(.undo, to: window()) == .nothingToUndo)
        #expect(moves.value.isEmpty)
    }

    @Test func restoreIsAMoveUndoCanTakeBack() {
        let (c, moves) = makeController()
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        let leftHalf = CGRect(x: 0, y: 25, width: 756, height: 920)
        c.apply(.left, to: window(start))
        c.apply(.restore, to: window(leftHalf))
        c.apply(.undo, to: window(start))
        #expect(moves.value.last == leftHalf)
    }

    /// Restore, undo it, restore again: the second restore goes back to
    /// where the first did — the frame undo left is the original again.
    @Test func restoreUndoRestoreGoesBackAgain() {
        let (c, moves) = makeController()
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        let leftHalf = CGRect(x: 0, y: 25, width: 756, height: 920)
        c.apply(.left, to: window(start))
        c.apply(.restore, to: window(leftHalf))
        c.apply(.undo, to: window(start))
        #expect(moves.value.last == leftHalf)
        #expect(c.apply(.restore, to: window(leftHalf)).landing?.rect == start)
        #expect(moves.value.last == start)
    }

    // MARK: - Forgetting

    /// A window closed takes what was remembered of it: nothing to restore,
    /// nothing to undo.
    @Test func aClosedWindowIsForgotten() {
        let (c, _) = makeController()
        let numbered = DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400), windowID: 11)
        c.apply(.left, to: numbered)
        #expect(c.memory.hasOriginal(for: numbered.key))
        c.forget(numbered.key)
        #expect(!c.memory.hasOriginal(for: numbered.key))
        #expect(c.apply(.undo, to: numbered) == .nothingToUndo)
    }

    /// An app quitting takes every one of its windows' memory — a pid is
    /// used again by a later app — and leaves other apps' alone.
    @Test func anAppQuittingIsForgottenWithItsWindows() {
        let (c, _) = makeController()
        let first = DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400), windowID: 11)
        let focused = DraggedWindow(id: 1, frame: CGRect(x: 100, y: 100, width: 500, height: 400))
        let other = DraggedWindow(id: 2, frame: CGRect(x: 300, y: 300, width: 500, height: 400), windowID: 21)
        for w in [first, focused, other] { c.apply(.left, to: w) }
        c.forgetApp(1)
        #expect(!c.memory.hasOriginal(for: first.key))
        #expect(!c.memory.hasOriginal(for: focused.key))
        #expect(c.memory.hasOriginal(for: other.key))
        #expect(c.memory.count == 1)
    }

    // MARK: - Part way, and not at all

    /// A window with a minimum size: the app takes the position and keeps
    /// its size at no less than `minimum`, as an Accessibility move does.
    private func makeStubborn(minimum: CGSize, displays: [CGRect]? = nil) -> (SnapController, Box<[CGRect]>) {
        let tried = Box<[CGRect]>([])
        let c = SnapController(
            mover: { _, target in
                tried.value.append(target)
                let size = CGSize(width: max(target.width, minimum.width), height: max(target.height, minimum.height))
                guard size == target.size else {
                    return .failure(SnapController.MoveError("That window refused to resize",
                                                             landed: CGRect(origin: target.origin, size: size)))
                }
                return .success(target)
            },
            displays: { displays ?? [self.screen] })
        return (c, tried)
    }

    /// Position set, size refused: the window has left its frame, so the
    /// refusal is said and undo takes it back.
    @Test func aMoveTheAppTookPartWayIsSaidAndCanBeUndone() {
        let (c, tried) = makeStubborn(minimum: CGSize(width: 900, height: 600))
        let start = CGRect(x: 300, y: 300, width: 500, height: 400)
        #expect(c.apply(.left, to: window(start)) == .refused("That window refused to resize"))
        let stopped = CGRect(x: 0, y: 25, width: 900, height: 920)
        #expect(c.apply(.undo, to: window(stopped)) != .nothingToUndo)
        #expect(tried.value.last == start)
    }

    /// Refused with the window where it was: there is nothing to undo.
    @Test func aRefusalThatLeftTheWindowWhereItWasLeavesNothingToUndo() {
        let (c, _) = makeController(fails: "refused")
        c.apply(.left, to: window())
        #expect(c.apply(.undo, to: window()) == .nothingToUndo)
    }

    /// ⌃⌥← on a window already on the left half moved nothing: undo has
    /// no step to take back, rather than one that does nothing.
    @Test func aMoveThatChangedNothingLeavesNothingToUndo() {
        let (c, moves) = makeController()
        let leftHalf = CGRect(x: 0, y: 25, width: 756, height: 920)
        #expect(c.apply(.left, to: window(leftHalf)).landing?.rect == leftHalf)
        #expect(c.apply(.undo, to: window(leftHalf)) == .nothingToUndo)
        #expect(moves.value == [leftHalf])
    }

    /// Smaller on a window at its minimum: refused once, and not stepped
    /// again from where it stopped, or it would creep across the screen a
    /// step a press. Larger, or the window moved, steps again.
    @Test func aSizeStepTheAppRefusedIsNotTriedAgainFromWhereItStopped() {
        let (c, tried) = makeStubborn(minimum: CGSize(width: 900, height: 500), displays: [wide])
        let start = CGRect(x: 700, y: 300, width: 1000, height: 600)
        #expect(c.apply(.smaller, to: window(start)) == .refused("That window refused to resize"))
        let stopped = CGRect(x: 800, y: 400, width: 900, height: 500)
        #expect(c.apply(.smaller, to: window(stopped)) == .refused("That window refused to resize"))
        #expect(tried.value.count == 1, "the second press moved nothing")

        c.apply(.larger, to: window(stopped))
        #expect(tried.value.count == 2)
        let elsewhere = CGRect(x: 100, y: 100, width: 1000, height: 600)
        c.apply(.smaller, to: window(elsewhere))
        #expect(tried.value.count == 3)
    }

    // MARK: - Repeating a shortcut

    // On the laptop's 1512: ½ = 756, ⅔ = 1008, ⅓ = 504.
    private let half = CGRect(x: 0, y: 25, width: 756, height: 920)
    private let twoThirds = CGRect(x: 0, y: 25, width: 1008, height: 920)
    private let third = CGRect(x: 0, y: 25, width: 504, height: 920)

    @Test func pressingLeftAgainCyclesHalfTwoThirdsThird() {
        let (c, moves) = makeController()
        c.apply(.left, to: window())
        c.apply(.left, to: window(half))
        c.apply(.left, to: window(twoThirds))
        c.apply(.left, to: window(third))
        #expect(moves.value == [half, twoThirds, third, half])
    }

    @Test func aPressAfterTheWindowMovedStartsAgain() {
        let (c, moves) = makeController()
        c.apply(.left, to: window())
        // Dragged away since: the press means what it says.
        c.apply(.left, to: window(CGRect(x: 200, y: 200, width: 600, height: 500)))
        #expect(moves.value == [half, half])
    }

    @Test func aFirstPressOnAWindowAlreadyAtTheHalfIsTheHalf() {
        let (c, moves) = makeController()
        // Put at the left half by the palette, not by the shortcut.
        c.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window())
        c.apply(.left, to: window(half))
        #expect(moves.value == [half, half], "not a repeat: the shortcut had not put it there")
        c.apply(.left, to: window(half))
        #expect(moves.value.last == twoThirds)
    }

    @Test func anotherCommandInBetweenIsNotARepeat() {
        let (c, moves) = makeController()
        c.apply(.left, to: window())
        c.apply(.maximize, to: window(half))
        c.apply(.left, to: window(screen))
        #expect(moves.value.last == half)
    }

    @Test func eachWindowRepeatsOnItsOwn() {
        let (c, moves) = makeController()
        c.apply(.left, to: DraggedWindow(id: 1, frame: CGRect(x: 300, y: 300, width: 500, height: 400)))
        c.apply(.left, to: DraggedWindow(id: 2, frame: half))
        #expect(moves.value == [half, half], "window 2 was never pressed: its first press is the half")
    }

    @Test func withNextDisplayARepeatCrossesToTheMirroredHalf() {
        let (c, moves) = makeTwoDisplays(behaviour: .nextDisplay)
        let rightHalf = CGRect(x: 756, y: 25, width: 756, height: 920)
        c.apply(.right, to: window())
        let outcome = c.apply(.right, to: window(rightHalf))
        // The external display's left half: the side the window arrives from.
        #expect(moves.value == [rightHalf, CGRect(x: 1512, y: 0, width: 960, height: 1080)])
        #expect(outcome.landing?.screen == 1)
        #expect(outcome.landing?.frame == GridFrame(col: 0, row: 0, cols: 12, rows: 12))
    }

    @Test func withNextDisplayAndOneDisplayARepeatStaysPut() {
        let (c, moves) = makeTwoDisplays(behaviour: .nextDisplay, displays: [laptop])
        c.apply(.left, to: window())
        c.apply(.left, to: window(half))
        #expect(moves.value == [half, half])
    }

    // MARK: - Which window of an app

    /// Two windows of one app: "A" is focused, "B" sits elsewhere.
    private let focusedFrame = CGRect(x: 0, y: 25, width: 700, height: 500)
    private let otherFrame = CGRect(x: 800, y: 300, width: 600, height: 400)

    private func frames(_ w: String) -> CGRect? {
        ["A": focusedFrame, "B": otherFrame][w]
    }

    @Test func theWindowAtTheFrameIsPickedNotTheFocusedOne() {
        let picked = SnapController.pick(at: otherFrame, focused: "A", windows: { ["A", "B"] }, frame: frames)
        #expect(picked == "B", "a dragged window of an app with two moves, not its focused one")
    }

    @Test func theFocusedWindowAtTheFrameIsPickedWithoutListingTheOthers() {
        let listed = Box(0)
        let picked = SnapController.pick(at: focusedFrame, focused: "A",
                                         windows: { listed.value += 1; return ["A", "B"] }, frame: frames)
        #expect(picked == "A")
        #expect(listed.value == 0, "the common case is one read")
    }

    @Test func aFrameWithinTwoPointsStillMatches() {
        let near = otherFrame.offsetBy(dx: 2, dy: -1)
        #expect(SnapController.pick(at: near, focused: "A", windows: { ["A", "B"] }, frame: frames) == "B")
    }

    @Test func withNoWindowAtTheFrameTheFocusedOneIsPicked() {
        let nowhere = CGRect(x: 5, y: 5, width: 10, height: 10)
        #expect(SnapController.pick(at: nowhere, focused: "A", windows: { ["A", "B"] }, frame: frames) == "A")
        #expect(SnapController.pick(at: nowhere, focused: nil as String?, windows: { ["A", "B"] }, frame: frames) == nil)
    }

    /// A desk, Fill or the shelf name the window by its number: when it is
    /// not at its frame, the app's focused window is not moved in its place
    /// — the window is reported unreachable instead.
    @Test func aNumberedWindowNotThereIsNotStoodInForByTheFocusedOne() {
        let nowhere = CGRect(x: 5, y: 5, width: 10, height: 10)
        #expect(SnapController.pick(at: nowhere, focused: "A", windows: { ["A", "B"] }, frame: frames,
                                    numbered: true) == nil)
        #expect(SnapController.pick(at: otherFrame, focused: "A", windows: { ["A", "B"] }, frame: frames,
                                    numbered: true) == "B", "found at its frame, it is still the one moved")
        #expect(SnapController.pick(at: nowhere, focused: "A", windows: { ["A", "B"] }, frame: frames,
                                    numbered: false) == "A", "a shortcut's window, caught focused, is the focused one")
    }

    // MARK: - Which display a frame is on

    @Test func aFrameIsOnTheDisplayHoldingItsCentre() {
        #expect(SnapController.display(holding: CGRect(x: 1400, y: 100, width: 400, height: 300),
                                       among: [laptop, external]) == 1)
        #expect(SnapController.display(holding: CGRect(x: 100, y: 100, width: 400, height: 300),
                                       among: [laptop, external]) == 0)
    }

    @Test func aFrameWhoseCentreIsOffEveryUsableAreaIsOnTheOneItOverlapsMost() {
        // Centre in the laptop's menu bar strip, above its usable area.
        #expect(SnapController.display(holding: CGRect(x: 100, y: 0, width: 300, height: 40),
                                       among: [laptop, external]) == 0)
        #expect(SnapController.display(holding: CGRect(x: 9000, y: 0, width: 10, height: 10),
                                       among: [laptop, external]) == nil)
    }
}
