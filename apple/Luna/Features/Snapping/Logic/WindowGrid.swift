import Foundation
import CoreGraphics

/// A rectangle on the snap grid, in grid units.
///
/// Row 0 is the **top**, matching Magnet's own command definitions
/// (`[[0,0],[24,6]]` is the top half) and matching the y-down coordinate space
/// the Accessibility API reports window frames in. Keeping one convention from
/// the grid all the way to `AXUIElementSetAttributeValue` is what stops the
/// usual flipped-Y bugs.
struct GridFrame: Hashable, Codable, Sendable {
    var col: Int
    var row: Int
    var cols: Int
    var rows: Int

    init(col: Int, row: Int, cols: Int, rows: Int) {
        self.col = col
        self.row = row
        self.cols = cols
        self.rows = rows
    }
}

/// Turns grid frames into screen rectangles.
///
/// 24 × 12 is Magnet's grid, adopted deliberately: it divides evenly into
/// halves, thirds, quarters and sixths, which is exactly the set of tilings
/// people ask for.
enum WindowGrid {

    static let columns = 24
    static let rows = 12

    /// Maps `frame` onto `bounds` — normally a screen's `visibleFrame`, so the
    /// menu bar and Dock are already excluded.
    ///
    /// Both edges of every cell are computed as a fraction of `bounds` and then
    /// rounded, rather than by multiplying a rounded cell width. That is what
    /// makes the tiling exact: column 12's left edge is computed by the same
    /// expression as column 11's right edge, so the two always land on the same
    /// pixel even when the width does not divide evenly.
    static func rect(_ frame: GridFrame, in bounds: CGRect, padding: CGFloat = 0) -> CGRect {
        // Half the padding comes off the outer bounds and half off each cell,
        // which leaves a uniform gap both between windows and at the screen edge.
        let field = bounds.insetBy(dx: padding / 2, dy: padding / 2)

        let c0 = clamp(frame.col, 0, columns)
        let c1 = clamp(frame.col + max(0, frame.cols), c0, columns)
        let r0 = clamp(frame.row, 0, rows)
        let r1 = clamp(frame.row + max(0, frame.rows), r0, rows)

        let x0 = edge(field.minX, field.width, c0, columns)
        let x1 = edge(field.minX, field.width, c1, columns)
        let y0 = edge(field.minY, field.height, r0, rows)
        let y1 = edge(field.minY, field.height, r1, rows)

        let cell = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        return cell.insetBy(dx: padding / 2, dy: padding / 2)
    }

    /// The position of grid line `index` along an axis.
    private static func edge(_ origin: CGFloat, _ length: CGFloat,
                             _ index: Int, _ divisions: Int) -> CGFloat {
        origin + (length * CGFloat(index) / CGFloat(divisions)).rounded()
    }

    private static func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
        min(hi, max(lo, v))
    }
}
