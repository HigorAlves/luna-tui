import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// The grid is the whole feature's arithmetic. If two zones disagree about
/// where the screen's midpoint is, tiled windows overlap by a pixel or leave a
/// gap — the thing people actually notice about a window manager.
///
/// 24 x 12 is Magnet's grid, and it is the right one: it divides evenly into
/// halves, thirds, quarters and sixths.
@Suite
struct WindowGridTests {

    /// A 14" MacBook Pro's visibleFrame, in the y-down space AX reports.
    private let screen = CGRect(x: 0, y: 25, width: 1512, height: 920)

    private func rect(_ c: Int, _ r: Int, _ w: Int, _ h: Int,
                      in bounds: CGRect? = nil, padding: CGFloat = 0) -> CGRect {
        WindowGrid.rect(GridFrame(col: c, row: r, cols: w, rows: h),
                        in: bounds ?? screen, padding: padding)
    }

    // MARK: - The grid itself

    @Test func theGridIsMagnetsTwentyFourByTwelve() {
        #expect(WindowGrid.columns == 24)
        #expect(WindowGrid.rows == 12)
    }

    @Test func aFullFrameIsTheWholeBounds() {
        #expect(rect(0, 0, 24, 12) == screen)
    }

    // MARK: - Halves

    @Test func theLeftHalfIsExactlyHalfTheWidthAndFullHeight() {
        let left = rect(0, 0, 12, 12)
        #expect(left.minX == screen.minX)
        #expect(left.width == screen.width / 2)
        #expect(left.height == screen.height)
    }

    @Test func theTopHalfStartsAtTheTopBecauseRowZeroIsTheTop() {
        // Magnet's grid is y-down: [[0,0],[24,6]] is the TOP half.
        let top = rect(0, 0, 24, 6)
        #expect(top.minY == screen.minY)
        #expect(top.height == screen.height / 2)
        let bottom = rect(0, 6, 24, 6)
        #expect(bottom.minY == screen.midY)
    }

    // MARK: - Tiling: the property that matters

    @Test func leftAndRightHalvesTileWithNoGapAndNoOverlap() {
        let l = rect(0, 0, 12, 12), r = rect(12, 0, 12, 12)
        #expect(l.maxX == r.minX, "a seam here is a visible gap or overlap")
        #expect(l.union(r) == screen)
        #expect(l.intersection(r).isEmpty)
    }

    @Test func theFourQuartersTileTheScreen() {
        let tl = rect(0, 0, 12, 6), tr = rect(12, 0, 12, 6)
        let bl = rect(0, 6, 12, 6), br = rect(12, 6, 12, 6)
        #expect(tl.union(tr).union(bl).union(br) == screen)
        for (a, b) in [(tl, tr), (tl, bl), (tr, br), (bl, br)] {
            #expect(a.intersection(b).isEmpty)
        }
    }

    /// 1512 / 3 is 504 exactly, so pick a width that does not divide evenly and
    /// prove the seams still meet.
    @Test func thirdsTileExactlyEvenOnAWidthThatDoesNotDivideByThree() {
        let odd = CGRect(x: 0, y: 0, width: 1511, height: 901)
        let a = rect(0, 0, 8, 12, in: odd)
        let b = rect(8, 0, 8, 12, in: odd)
        let c = rect(16, 0, 8, 12, in: odd)
        #expect(a.maxX == b.minX)
        #expect(b.maxX == c.minX)
        #expect(a.minX == odd.minX)
        #expect(c.maxX == odd.maxX)
        #expect(a.union(b).union(c) == odd)
    }

    @Test func everyColumnSeamIsSharedByItsNeighbours() {
        // The strongest form: walk all 24 single-column strips and check each
        // one starts where the last ended.
        var cursor = screen.minX
        for col in 0..<24 {
            let strip = rect(col, 0, 1, 12)
            #expect(strip.minX == cursor, "column \(col) does not meet column \(col - 1)")
            cursor = strip.maxX
        }
        #expect(cursor == screen.maxX)
    }

    @Test func everyRowSeamIsSharedByItsNeighbours() {
        var cursor = screen.minY
        for row in 0..<12 {
            let strip = rect(0, row, 24, 1)
            #expect(strip.minY == cursor, "row \(row) does not meet row \(row - 1)")
            cursor = strip.maxY
        }
        #expect(cursor == screen.maxY)
    }

    // MARK: - visibleFrame

    @Test func rectsAreComputedAgainstWhateverBoundsAreGiven() {
        // Callers pass visibleFrame, so the menu bar and Dock are already
        // excluded — the grid must never reach outside what it is handed.
        let inset = CGRect(x: 100, y: 50, width: 800, height: 600)
        let full = rect(0, 0, 24, 12, in: inset)
        #expect(full == inset)
        #expect(rect(0, 0, 12, 12, in: inset).minX == 100)
    }

    // MARK: - Padding

    @Test func paddingPutsAUniformGapBetweenWindowsAndTheScreenEdge() {
        let p: CGFloat = 10
        let l = rect(0, 0, 12, 12, padding: p)
        let r = rect(12, 0, 12, 12, padding: p)
        #expect(r.minX - l.maxX == p, "the gap between tiled windows is the padding")
        #expect(l.minX - screen.minX == p, "and so is the gap to the screen edge")
        #expect(screen.maxX - r.maxX == p)
        #expect(l.minY - screen.minY == p)
    }

    @Test func zeroPaddingIsTheDefaultAndRestoresExactTiling() {
        #expect(rect(0, 0, 12, 12) == rect(0, 0, 12, 12, padding: 0))
        #expect(rect(0, 0, 12, 12).maxX == rect(12, 0, 12, 12).minX)
    }

    // MARK: - Degenerate input

    @Test func aFrameReachingOutsideTheGridIsClampedRatherThanEscapingTheScreen() {
        let over = rect(20, 10, 99, 99)
        #expect(over.maxX <= screen.maxX)
        #expect(over.maxY <= screen.maxY)
    }

    @Test func aZeroSizedFrameProducesAnEmptyRectRatherThanANegativeOne() {
        let empty = rect(5, 5, 0, 0)
        #expect(empty.width >= 0)
        #expect(empty.height >= 0)
    }
}
