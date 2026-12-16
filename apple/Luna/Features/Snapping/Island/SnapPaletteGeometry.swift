import Foundation
import CoreGraphics

/// Where everything on the snapping palette sits inside the expanded island.
///
/// Computed from constants rather than measured with a `GeometryReader`, for the
/// same reason `botPosition` and `islandSize` are: the hit-test happens outside
/// SwiftUI entirely, from the global mouse monitors, and it must agree with what
/// was drawn to the pixel.
///
/// Measuring was tried first and did not survive contact: `frame(in: .global)`
/// inside the island's hosting view reported the grid at y −11…75 while it was
/// drawn at y 52…140, so every hover silently missed. One set of constants used
/// by both the drawing and the hit-test cannot disagree.
///
/// Everything is island-local, y-down from the island's top-left corner, on
/// the read island (`IslandConst.expandedWidth` × 248) (docs/design/island/island-redesign.html).
enum SnapPaletteGeometry {

    /// Cards, or the ⇧ grid over the same area.
    enum Mode: Equatable, Sendable { case cards, grid }

    // MARK: - The eight cards

    /// Two rows of four, starting where every view's content starts.
    static let cardsPerRow = 4
    static let cardOrigin = CGPoint(x: IslandConst.contentLeading, y: 58)
    static let cardSize = CGSize(width: 125, height: 78)
    /// From one card's corner to the next: 8 pt across, 10 pt down.
    static let cardStride = CGSize(width: 133, height: 88)

    /// The card in slot `index`, in reading order.
    static func cardRect(_ index: Int) -> CGRect {
        CGRect(x: cardOrigin.x + CGFloat(index % cardsPerRow) * cardStride.width,
               y: cardOrigin.y + CGFloat(index / cardsPerRow) * cardStride.height,
               width: cardSize.width, height: cardSize.height)
    }

    /// A card's zones are its miniature of the screen, inset this far...
    static let zoneInset: CGFloat = 5
    /// ...with this much between two zones: each gives up half on every side.
    static let zoneGap: CGFloat = 3

    /// Where a grid frame sits on card `card`.
    static func zoneRect(card: Int, frame: GridFrame) -> CGRect {
        zoneRect(frame, in: cardRect(card))
    }

    /// Where a grid frame sits on a card drawn at `card`, `scale` times the
    /// island's: what a card looks like, wherever it is drawn — the island,
    /// and Settings → Snapping's slots in small.
    static func zoneRect(_ frame: GridFrame, in card: CGRect, scale: CGFloat = 1) -> CGRect {
        let inset = zoneInset * scale, gap = zoneGap * scale
        let inner = card.insetBy(dx: inset, dy: inset)
        let cols = CGFloat(WindowGrid.columns), rows = CGFloat(WindowGrid.rows)
        return CGRect(x: inner.minX + CGFloat(frame.col) / cols * inner.width + gap / 2,
                      y: inner.minY + CGFloat(frame.row) / rows * inner.height + gap / 2,
                      width: CGFloat(frame.cols) / cols * inner.width - gap,
                      height: CGFloat(frame.rows) / rows * inner.height - gap)
    }

    // MARK: - The ⇧ grid

    /// The grid covers the cards' area, 12 × 6: each cell is two of the
    /// 24 × 12 grid's columns and two of its rows.
    static let gridRect = CGRect(x: IslandConst.contentLeading, y: 58, width: 524, height: 166)
    static let gridColumns = 12, gridRows = 6
    /// Drawn between cells; the hit-test ignores it, so a sweep never drops out.
    static let gridGap: CGFloat = 3

    /// The cell as drawn, gaps taken out.
    static func cellRect(_ cell: GridCell) -> CGRect {
        let w = (gridRect.width - gridGap * CGFloat(gridColumns - 1)) / CGFloat(gridColumns)
        let h = (gridRect.height - gridGap * CGFloat(gridRows - 1)) / CGFloat(gridRows)
        return CGRect(x: gridRect.minX + CGFloat(cell.col) * (w + gridGap),
                      y: gridRect.minY + CGFloat(cell.row) * (h + gridGap),
                      width: w, height: h)
    }

    /// The cell under a point anywhere on the grid, nil off it.
    static func gridCell(at point: CGPoint) -> GridCell? {
        guard gridRect.contains(point) else { return nil }
        let col = Int((point.x - gridRect.minX) / gridRect.width * CGFloat(gridColumns))
        let row = Int((point.y - gridRect.minY) / gridRect.height * CGFloat(gridRows))
        return GridCell(col: min(col, gridColumns - 1), row: min(row, gridRows - 1))
    }

    /// The frame two cells sweep out, whichever corner the sweep started
    /// from, on the 24 × 12 grid a window is snapped to.
    static func gridFrame(anchor: GridCell, to cell: GridCell) -> GridFrame {
        let scale = (cols: WindowGrid.columns / gridColumns, rows: WindowGrid.rows / gridRows)
        let c0 = min(anchor.col, cell.col), c1 = max(anchor.col, cell.col)
        let r0 = min(anchor.row, cell.row), r1 = max(anchor.row, cell.row)
        return GridFrame(col: c0 * scale.cols, row: r0 * scale.rows,
                         cols: (c1 - c0 + 1) * scale.cols, rows: (r1 - r0 + 1) * scale.rows)
    }

    // MARK: - The header

    /// The header's row, right of the rail: the hovered size's name on the
    /// left, the display chips and the ⇧ Grid pill on the right.
    static let header = CGRect(x: IslandConst.contentLeading, y: 12,
                               width: IslandConst.expandedWidth - IslandConst.contentLeading - 18, height: 38)
    /// "⇧ Grid", at the header's right edge.
    static let gridPill = CGRect(x: header.maxX - 64, y: header.midY - 12, width: 64, height: 24)

    /// The display chips run right to left from the grid pill and take at
    /// most this much of the header, so the hovered size's name keeps its room.
    private static let chipsMaxWidth: CGFloat = 288
    private static let chipWidth: CGFloat = 96
    private static let chipsEnd = gridPill.minX - 12

    /// Display `index`'s chip, in `DisplayOrder`; nil with a single display,
    /// where there is nowhere else to send a window.
    static func displayChip(_ index: Int, of count: Int) -> CGRect? {
        guard count > 1, index >= 0, index < count else { return nil }
        let width = min(chipWidth, chipsMaxWidth / CGFloat(count))
        return CGRect(x: chipsEnd - CGFloat(count - index) * width, y: header.midY - 13, width: width, height: 26)
    }

    // MARK: - The keyboard palette

    // Drawn only: the keys walk these, the pointer does not hit-test them.

    /// Sizes | Desks, at the header's right edge, where it stays on both
    /// sides. ⌃⌥S has no display chip to rest on, so none is drawn.
    static let keysSegment = CGRect(x: header.maxX - 112, y: header.midY - 13, width: 112, height: 26)
    /// "G Grid", left of the sides, on the Sizes side only.
    static let keysGridPill = CGRect(x: keysSegment.minX - 12 - gridPill.width, y: gridPill.minY,
                                     width: gridPill.width, height: gridPill.height)

    /// The Desks side lists this many desks at a time, one under another.
    static let deskRows = 3
    /// The desk in row `row` of the Desks side.
    static func deskRow(_ row: Int) -> CGRect {
        CGRect(x: IslandConst.contentLeading, y: 56 + CGFloat(row) * 52, width: header.width, height: 46)
    }

    /// One line of key hints under the cards, or under the desks.
    static let keyHints = CGRect(x: IslandConst.contentLeading, y: 229, width: header.width, height: 14)

    // MARK: - The rail

    /// The buddy on the rail takes a window to park it.
    static let parkCentre = IslandConst.rail(height: IslandConst.read)
    static let parkRadius = IslandConst.railDiameter / 2

    // MARK: - Hit-testing

    /// What `point` is over: the rail, a display chip, then a zone or a grid
    /// cell; nil over anything else, a gap between zones included.
    static func target(at point: CGPoint, cards: [PaletteCard], mode: Mode, displays: Int) -> SnapTarget? {
        if hypot(point.x - parkCentre.x, point.y - parkCentre.y) <= parkRadius { return .park }
        for i in 0..<max(displays, 0) where displayChip(i, of: displays)?.contains(point) == true {
            return .display(i)
        }
        switch mode {
        case .grid:
            return gridCell(at: point).map { .grid(col: $0.col, row: $0.row) }
        case .cards:
            for (ci, card) in cards.enumerated().prefix(PaletteSlots.count) where cardRect(ci).contains(point) {
                // Last drawn is on top: center over maximize.
                if let zone = card.zones.last(where: { zoneRect(card: ci, frame: $0.frame).contains(point) }) {
                    return .zone(card: ci, id: zone.id, frame: zone.frame)
                }
                return nil
            }
            return nil
        }
    }
}
