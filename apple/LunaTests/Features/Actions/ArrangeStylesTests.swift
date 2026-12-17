import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

struct ArrangeStylesTests {
    private func area(_ frames: [GridFrame]) -> Int { frames.reduce(0) { $0 + $1.cols * $1.rows } }
    private func overlaps(_ a: GridFrame, _ b: GridFrame) -> Bool {
        a.col < b.col + b.cols && b.col < a.col + a.cols && a.row < b.row + b.rows && b.row < a.row + a.rows
    }
    private func tiles(_ f: [GridFrame]) -> Bool {
        guard area(f) == WindowGrid.columns * WindowGrid.rows else { return false }
        for i in f.indices { for j in f.indices where j > i { if overlaps(f[i], f[j]) { return false } } }
        return true
    }

    @Test(arguments: 1...9) func anEvenGridTilesTheScreen(n: Int) {
        for portrait in [false, true] {
            let f = ArrangeStyles.frames(.evenGrid, count: n, portrait: portrait)
            #expect(f.count == n)
            #expect(tiles(f), "\(n) portrait \(portrait)")
            // More columns than rows on a landscape display, the reverse on a portrait one.
            let cols = Set(f.map(\.col)).count, rows = Set(f.map(\.row)).count
            #expect(portrait ? rows >= cols : cols >= rows, "\(n) portrait \(portrait)")
        }
    }

    @Test func anEvenGridsFixedShapes() {
        #expect(ArrangeStyles.frames(.evenGrid, count: 4, portrait: false).map(\.cols) == [12, 12, 12, 12])
        #expect(ArrangeStyles.frames(.evenGrid, count: 3, portrait: false).map(\.cols) == [8, 8, 8])
        #expect(ArrangeStyles.frames(.evenGrid, count: 3, portrait: true).map(\.rows) == [4, 4, 4])
        // 5 → 3 + 2: the last row's two share the width.
        #expect(ArrangeStyles.frames(.evenGrid, count: 5, portrait: false).suffix(2).map(\.cols) == [12, 12])
        #expect(ArrangeStyles.frames(.evenGrid, count: 5, portrait: true).suffix(2).map(\.rows) == [6, 6])
    }

    @Test func sideBySideStacksOnAPortraitDisplay() {
        #expect(ArrangeStyles.frames(.sideBySide, count: 4, portrait: false)
                == [GridFrame(col: 0, row: 0, cols: 12, rows: 12), GridFrame(col: 12, row: 0, cols: 12, rows: 12)])
        #expect(ArrangeStyles.frames(.sideBySide, count: 2, portrait: true)
                == [GridFrame(col: 0, row: 0, cols: 24, rows: 6), GridFrame(col: 0, row: 6, cols: 24, rows: 6)])
        #expect(ArrangeStyles.frames(.sideBySide, count: 1, portrait: false) == [GridFrame(col: 0, row: 0, cols: 24, rows: 12)])
    }

    @Test func oneInFront() {
        #expect(ArrangeStyles.frames(.oneInFront, count: 1, portrait: false) == [GridFrame(col: 0, row: 0, cols: 24, rows: 12)])
        #expect(ArrangeStyles.frames(.oneInFront, count: 3, portrait: false)
                == [GridFrame(col: 5, row: 0, cols: 14, rows: 12), GridFrame(col: 0, row: 0, cols: 5, rows: 12),
                    GridFrame(col: 19, row: 0, cols: 5, rows: 12)])
        #expect(ArrangeStyles.frames(.oneInFront, count: 2, portrait: false).map(\.cols) == [16, 8])
        #expect(ArrangeStyles.frames(.oneInFront, count: 3, portrait: true).first == GridFrame(col: 0, row: 0, cols: 24, rows: 8))
        // More than three share the sidebars by rows: four puts two on the right, six rows each.
        let four = ArrangeStyles.frames(.oneInFront, count: 4, portrait: false)
        #expect(four.filter { $0.col == 19 }.map(\.rows) == [6, 6])
        for n in 1...9 {
            #expect(tiles(ArrangeStyles.frames(.oneInFront, count: n, portrait: false)), "\(n)")
            #expect(tiles(ArrangeStyles.frames(.oneInFront, count: n, portrait: true)), "\(n) portrait")
        }
    }

    @Test func theCountIsClamped() {
        #expect(ArrangeStyles.frames(.evenGrid, count: 14, portrait: false).count == ArrangeStyles.most)
        #expect(ArrangeStyles.frames(.evenGrid, count: 0, portrait: false).isEmpty)
    }

    @Test func theGapIsRespected() {
        let usable = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let r = ArrangeStyles.rects(.sideBySide, count: 2, usable: usable, padding: 10)
        #expect(r[1].minX - r[0].maxX == 10)
        #expect(r[0].minX - usable.minX == 10)
        #expect(usable.maxX - r[1].maxX == 10)
        #expect(r[0].minY - usable.minY == 10)
        #expect(ArrangeStyles.most == 9)
    }
}
