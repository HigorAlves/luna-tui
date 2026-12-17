import CoreGraphics

/// The three ways Luna arranges a display's windows, as frames on the
/// 24 × 12 grid: one in front, an even grid, side by side.
///
/// Pure, so the planner and the island's thumbnails draw the same frames.
/// The windows come in the order they will be placed, the front window first.
/// A portrait display stacks what a landscape one lays side by side, so every
/// style reads along the display's long side.
enum ArrangeStyles {

    /// The most windows one arrangement places. Past nine a window is too small
    /// to use, and the rest are left where they are.
    static let most = 9

    /// The frames for `count` windows, in order. Side by side gives at most two:
    /// the windows past the second stay where they are.
    static func frames(_ style: LunaRequest.Style, count: Int, portrait: Bool) -> [GridFrame] {
        let n = min(max(count, 0), most)
        guard n > 0 else { return [] }
        switch style {
        case .evenGrid:   return evenGrid(n, portrait: portrait)
        case .sideBySide: return sideBySide(n, portrait: portrait)
        case .oneInFront: return oneInFront(n, portrait: portrait)
        }
    }

    /// The frames on a display's usable area, with `padding` between windows and
    /// at the edges, through `WindowGrid.rect` as every snap is.
    static func rects(_ style: LunaRequest.Style, count: Int, usable: CGRect, padding: CGFloat) -> [CGRect] {
        frames(style, count: count, portrait: usable.height > usable.width)
            .map { WindowGrid.rect($0, in: usable, padding: padding) }
    }

    // MARK: - Styles

    /// Slots along a line and lines, for 1…9 windows on a landscape display:
    /// never more lines than slots, so the grid is wider than it is tall.
    private static let evenShape: [(slots: Int, lines: Int)] = [
        (1, 1), (2, 1), (3, 1), (2, 2), (3, 2), (3, 2), (3, 3), (3, 3), (3, 3),
    ]

    /// Lines of equal windows, filled in reading order; a short last line widens
    /// its windows to fill. Landscape lines are rows, portrait lines columns.
    private static func evenGrid(_ n: Int, portrait: Bool) -> [GridFrame] {
        let (slots, lines) = evenShape[n - 1]
        var frames: [GridFrame] = []
        for line in 0..<lines {
            let k = line == lines - 1 ? n - slots * (lines - 1) : slots
            for slot in 0..<k {
                frames.append(cell(across: (line, lines), along: (slot, k), portrait: portrait))
            }
        }
        return frames
    }

    /// Two halves of the display; one window takes all of it.
    private static func sideBySide(_ n: Int, portrait: Bool) -> [GridFrame] {
        guard n > 1 else { return [full] }
        return (0..<2).map { cell(across: (0, 1), along: ($0, 2), portrait: portrait) }
    }

    /// The front window large and the rest beside it. Landscape: two windows
    /// split ⅔ + ⅓; three or more put the front one in the wide center, as
    /// `SnapCommand`'s Wide Center, and share the two sidebars by rows, an odd
    /// one out going to the right. Portrait: the front window takes the top
    /// eight rows and the rest share the bottom four.
    private static func oneInFront(_ n: Int, portrait: Bool) -> [GridFrame] {
        guard n > 1 else { return [full] }
        if portrait {
            let rest = n - 1
            return [GridFrame(col: 0, row: 0, cols: WindowGrid.columns, rows: 8)]
                + (0..<rest).map { i in
                    let (start, length) = span(i, of: rest, in: WindowGrid.columns)
                    return GridFrame(col: start, row: 8, cols: length, rows: WindowGrid.rows - 8)
                }
        }
        if n == 2 {
            return [GridFrame(col: 0, row: 0, cols: 16, rows: WindowGrid.rows),
                    GridFrame(col: 16, row: 0, cols: 8, rows: WindowGrid.rows)]
        }
        let rest = n - 1
        let leftCount = rest / 2, rightCount = rest - leftCount
        let sidebar = { (col: Int, i: Int, of: Int) -> GridFrame in
            let (start, length) = span(i, of: of, in: WindowGrid.rows)
            return GridFrame(col: col, row: start, cols: 5, rows: length)
        }
        // Alternate left and right while both have room, so the order reads
        // across the display; the right sidebar's extra window comes last.
        var frames = [GridFrame(col: 5, row: 0, cols: 14, rows: WindowGrid.rows)]
        for i in 0..<rightCount {
            if i < leftCount { frames.append(sidebar(0, i, leftCount)) }
            frames.append(sidebar(19, i, rightCount))
        }
        return frames
    }

    // MARK: - Helpers

    private static let full = GridFrame(col: 0, row: 0, cols: WindowGrid.columns, rows: WindowGrid.rows)

    /// Window `along.0` of `along.1` on line `across.0` of `across.1`. Landscape
    /// lines are rows and windows sit along them; portrait swaps the two axes.
    private static func cell(across: (Int, Int), along: (Int, Int), portrait: Bool) -> GridFrame {
        if portrait {
            let (col, cols) = span(across.0, of: across.1, in: WindowGrid.columns)
            let (row, rows) = span(along.0, of: along.1, in: WindowGrid.rows)
            return GridFrame(col: col, row: row, cols: cols, rows: rows)
        }
        let (row, rows) = span(across.0, of: across.1, in: WindowGrid.rows)
        let (col, cols) = span(along.0, of: along.1, in: WindowGrid.columns)
        return GridFrame(col: col, row: row, cols: cols, rows: rows)
    }

    /// Part `i` of `parts` equal parts of `total` grid units. Both edges come from
    /// the same division, so the parts tile `total` exactly even when it does not
    /// divide evenly (five windows across 24 columns).
    private static func span(_ i: Int, of parts: Int, in total: Int) -> (start: Int, length: Int) {
        let start = total * i / parts, end = total * (i + 1) / parts
        return (start, end - start)
    }
}
