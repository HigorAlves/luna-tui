import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// The moves beyond a single grid frame: a repeated shortcut, another display,
/// a step larger or smaller, thirds on a portrait display. All in the y-down
/// space Accessibility and `WindowGrid` share.
@Suite
struct SnapMovesTests {

    /// A 14" MacBook Pro's usable area: 1512 wide, menu bar off the top.
    private let s = CGRect(x: 0, y: 25, width: 1512, height: 944)

    // MARK: - Repeating a shortcut cycles sizes

    @Test func leftCycles() {
        let half = WindowGrid.rect(.init(col: 0, row: 0, cols: 12, rows: 12), in: s)
        #expect(SnapCycle.next(.left, windowFrame: half, usable: s, padding: 0, behaviour: .cycleSizes) == .command(.leftTwoThirds))
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 300, y: 300, width: 400, height: 300), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.left))
    }

    @Test func leftGoesHalfThenTwoThirdsThenThirdThenHalf() {
        // ½ = 756, ⅔ = 1008, ⅓ = 504 of 1512.
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 0, y: 25, width: 756, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.leftTwoThirds))
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 0, y: 25, width: 1008, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.leftThird))
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 0, y: 25, width: 504, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.left))
    }

    @Test func rightCyclesTheSameWay() {
        #expect(SnapCycle.next(.right, windowFrame: CGRect(x: 756, y: 25, width: 756, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.rightTwoThirds))
        #expect(SnapCycle.next(.right, windowFrame: CGRect(x: 504, y: 25, width: 1008, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.rightThird))
        #expect(SnapCycle.next(.right, windowFrame: CGRect(x: 1008, y: 25, width: 504, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.right))
    }

    /// Apps round a frame they are given; two points either way is still there.
    @Test func aWindowWithinTwoPointsCountsAsThere() {
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 1, y: 27, width: 754, height: 943), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.leftTwoThirds))
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 0, y: 25, width: 759, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.left),
                "three points off is somewhere else")
    }

    @Test func theCycleKnowsTheGap() {
        // With an 8 pt gap the left half is (8, 33, 744, 928).
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 8, y: 33, width: 744, height: 928), usable: s, padding: 8, behaviour: .cycleSizes) == .command(.leftTwoThirds))
    }

    @Test func otherShortcutsDoNotCycle() {
        let top = CGRect(x: 0, y: 25, width: 1512, height: 472)
        #expect(SnapCycle.next(.top, windowFrame: top, usable: s, padding: 0, behaviour: .cycleSizes) == .command(.top))
        #expect(SnapCycle.next(.maximize, windowFrame: s, usable: s, padding: 0, behaviour: .cycleSizes) == .command(.maximize))
    }

    @Test func aWindowOnTheOtherSidesCycleStartsThisOne() {
        // At the left two thirds, pressing right is a plain right half.
        #expect(SnapCycle.next(.right, windowFrame: CGRect(x: 0, y: 25, width: 1008, height: 944), usable: s, padding: 0, behaviour: .cycleSizes) == .command(.right))
    }

    // MARK: - Or moves to the next display

    @Test func withNextDisplayARepeatCrossesToTheMirroredHalf() {
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 0, y: 25, width: 756, height: 944), usable: s, padding: 0, behaviour: .nextDisplay)
                == .display(.previous, landing: .right))
        #expect(SnapCycle.next(.right, windowFrame: CGRect(x: 756, y: 25, width: 756, height: 944), usable: s, padding: 0, behaviour: .nextDisplay)
                == .display(.next, landing: .left))
    }

    @Test func withNextDisplayAFirstPressIsTheHalf() {
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 300, y: 300, width: 400, height: 300), usable: s, padding: 0, behaviour: .nextDisplay) == .command(.left))
        #expect(SnapCycle.next(.left, windowFrame: CGRect(x: 0, y: 25, width: 1008, height: 944), usable: s, padding: 0, behaviour: .nextDisplay) == .command(.left))
    }

    // MARK: - Display order

    @Test func displaysAreOrderedLeftToRightThenTopToBottom() {
        let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let studio = CGRect(x: 1512, y: -458, width: 2560, height: 1440)
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        #expect(DisplayOrder.sorted([studio, builtIn, left]) == [left, builtIn, studio])
        #expect(DisplayOrder.sorted([builtIn, above]) == [above, builtIn], "same left edge: the higher one first")
    }

    @Test func theNeighbourWrapsAndOneDisplayHasNone() {
        #expect(DisplayMove.neighbour(of: 0, count: 2, .next) == 1)
        #expect(DisplayMove.neighbour(of: 1, count: 2, .next) == 0)
        #expect(DisplayMove.neighbour(of: 0, count: 3, .previous) == 2)
        #expect(DisplayMove.neighbour(of: 2, count: 3, .previous) == 1)
        #expect(DisplayMove.neighbour(of: 0, count: 1, .next) == nil)
    }

    // MARK: - Moving between displays keeps the window's share

    @Test func displayMoveKeepsShare() {
        let a = CGRect(x: 0, y: 0, width: 1000, height: 500), b = CGRect(x: 1000, y: -200, width: 2000, height: 1000)
        #expect(DisplayMove.frame(CGRect(x: 500, y: 0, width: 500, height: 250), from: a, to: b) == CGRect(x: 2000, y: -200, width: 1000, height: 500))
    }

    @Test func aMovedFrameIsRounded() {
        let a = CGRect(x: 0, y: 0, width: 1000, height: 500)
        // 333/1000 of 1512 is 503.496.
        #expect(DisplayMove.frame(CGRect(x: 333, y: 0, width: 333, height: 250), from: a, to: s)
                == CGRect(x: 503, y: 25, width: 503, height: 472))
    }

    @Test func aMovedFrameStaysInsideTheTarget() {
        // Hanging off the right of its own display: it lands flush right.
        let a = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let b = CGRect(x: 1000, y: 0, width: 800, height: 400)
        #expect(DisplayMove.frame(CGRect(x: 600, y: 0, width: 500, height: 250), from: a, to: b)
                == CGRect(x: 1400, y: 0, width: 400, height: 200))
        #expect(DisplayMove.frame(CGRect(x: -50, y: -20, width: 1100, height: 540), from: a, to: b) == b)
    }

    // MARK: - Larger and smaller

    /// 2400 × 1200 so a step is 100 both ways: 1/24 of the width, 1/12 of the height.
    private let wide = CGRect(x: 0, y: 0, width: 2400, height: 1200)

    @Test func largerMovesEveryEdgeOutOneStep() {
        #expect(ResizeStep.frame(CGRect(x: 700, y: 300, width: 1000, height: 600), .larger, usable: wide)
                == CGRect(x: 600, y: 200, width: 1200, height: 800))
    }

    @Test func smallerMovesEveryEdgeInOneStep() {
        #expect(ResizeStep.frame(CGRect(x: 700, y: 300, width: 1000, height: 600), .smaller, usable: wide)
                == CGRect(x: 800, y: 400, width: 800, height: 400))
    }

    @Test func largerStopsAtTheEdgesOfTheUsableArea() {
        #expect(ResizeStep.frame(CGRect(x: 0, y: 0, width: 1200, height: 1200), .larger, usable: wide)
                == CGRect(x: 0, y: 0, width: 1300, height: 1200))
        #expect(ResizeStep.frame(wide, .larger, usable: wide) == wide)
        // The laptop's left half grows one 63 pt step to the right only.
        #expect(ResizeStep.frame(CGRect(x: 0, y: 25, width: 756, height: 944), .larger, usable: s)
                == CGRect(x: 0, y: 25, width: 819, height: 944))
    }

    @Test func smallerStopsAtAQuarterOfTheUsableArea() {
        // A quarter of 2400 × 1200 is 600 × 300.
        #expect(ResizeStep.frame(CGRect(x: 850, y: 400, width: 700, height: 400), .smaller, usable: wide)
                == CGRect(x: 900, y: 450, width: 600, height: 300))
        #expect(ResizeStep.frame(CGRect(x: 900, y: 450, width: 600, height: 300), .smaller, usable: wide)
                == CGRect(x: 900, y: 450, width: 600, height: 300))
    }

    @Test func smallerNeverGrowsAWindowAlreadyUnderAQuarter() {
        #expect(ResizeStep.frame(CGRect(x: 100, y: 100, width: 400, height: 200), .smaller, usable: wide)
                == CGRect(x: 100, y: 100, width: 400, height: 200))
    }

    @Test func smallerRespectsTheWindowsOwnMinimum() {
        #expect(ResizeStep.frame(CGRect(x: 700, y: 300, width: 1000, height: 600), .smaller, usable: wide,
                                 minimum: CGSize(width: 900, height: 500))
                == CGRect(x: 750, y: 350, width: 900, height: 500))
    }

    // MARK: - Thirds on a portrait display

    private let portrait = CGRect(x: 0, y: 0, width: 1080, height: 1920)

    @Test func onAPortraitDisplayThirdsAreRows() {
        func f(_ col: Int, _ cols: Int) -> GridFrame { .init(col: col, row: 0, cols: cols, rows: 12) }
        #expect(PortraitThirds.frame(f(0, 8), usable: portrait)  == GridFrame(col: 0, row: 0, cols: 24, rows: 4))
        #expect(PortraitThirds.frame(f(8, 8), usable: portrait)  == GridFrame(col: 0, row: 4, cols: 24, rows: 4))
        #expect(PortraitThirds.frame(f(16, 8), usable: portrait) == GridFrame(col: 0, row: 8, cols: 24, rows: 4))
        #expect(PortraitThirds.frame(f(0, 16), usable: portrait) == GridFrame(col: 0, row: 0, cols: 24, rows: 8))
        #expect(PortraitThirds.frame(f(8, 16), usable: portrait) == GridFrame(col: 0, row: 4, cols: 24, rows: 8))
    }

    @Test func onAPortraitDisplayOtherSizesAreUnchanged() {
        let half = GridFrame(col: 0, row: 0, cols: 12, rows: 12)
        let quarter = GridFrame(col: 0, row: 0, cols: 12, rows: 6)
        #expect(PortraitThirds.frame(half, usable: portrait) == half)
        #expect(PortraitThirds.frame(quarter, usable: portrait) == quarter)
    }

    @Test func onALandscapeDisplayThirdsStayColumns() {
        let third = GridFrame(col: 0, row: 0, cols: 8, rows: 12)
        #expect(PortraitThirds.frame(third, usable: s) == third)
    }
}
