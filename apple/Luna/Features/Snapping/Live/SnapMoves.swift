import Foundation
import CoreGraphics

// Moves beyond a single grid frame, as pure functions over rects. Everything is
// in the y-down space Accessibility and `WindowGrid` share (`DesktopSpace`), so
// a usable area here is already flipped.

// MARK: - Repeating a shortcut

/// What pressing a shortcut again does: Settings → Snapping → Behaviour.
enum RepeatBehaviour: String, Codable, CaseIterable, Sendable {
    /// ⌃⌥← again goes ½ → ⅔ → ⅓, as Rectangle and Magnet's power users expect.
    case cycleSizes
    /// ⌃⌥← again carries the window to the display on the left.
    case nextDisplay
}

/// Resolves a pressed shortcut against where the window already is.
enum SnapCycle {

    enum Step: Equatable, Sendable {
        /// Apply this command, which may be the one pressed.
        case command(SnapCommand.ID)
        /// Cross to the neighbouring display, landing at this command's frame:
        /// the half on the side the window arrives from.
        case display(DisplayMove.Direction, landing: SnapCommand.ID)
    }

    /// The sizes a repeat steps through. Only the side halves cycle: they are
    /// the ones with a two-thirds and a third on the same edge.
    static let cycles: [SnapCommand.ID: [SnapCommand.ID]] = [
        .left:  [.left, .leftTwoThirds, .leftThird],
        .right: [.right, .rightTwoThirds, .rightThird],
    ]

    /// How far a window may sit from a frame and still count as there: apps
    /// round the frame they are given.
    static let tolerance: CGFloat = 2

    static func next(_ id: SnapCommand.ID, windowFrame: CGRect, usable: CGRect,
                     padding: CGFloat, behaviour: RepeatBehaviour) -> Step {
        guard let cycle = cycles[id] else { return .command(id) }
        func sits(at step: SnapCommand.ID) -> Bool {
            guard let frame = SnapCommand.defaults.first(where: { $0.id == step })?.target else { return false }
            return isClose(windowFrame, WindowGrid.rect(frame, in: usable, padding: padding))
        }
        switch behaviour {
        case .cycleSizes:
            // Only a window at a step of this cycle moves on; anywhere else,
            // the press means what it says.
            guard let at = cycle.firstIndex(where: sits) else { return .command(id) }
            return .command(cycle[(at + 1) % cycle.count])
        case .nextDisplay:
            guard sits(at: id) else { return .command(id) }
            return id == .left ? .display(.previous, landing: .right) : .display(.next, landing: .left)
        }
    }

    static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }
}

// MARK: - Displays

/// The order "next display" walks: left to right, and top to bottom where two
/// share a left edge. `NSScreen.screens` is in no spatial order, so a desk's
/// display index and the next-display keys both use this one.
enum DisplayOrder {
    static func sorted(_ rects: [CGRect]) -> [CGRect] {
        rects.sorted(by: precedes)
    }

    static func precedes(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX != b.minX ? a.minX < b.minX : a.minY < b.minY
    }
}

enum DisplayMove {

    enum Direction: Equatable, Sendable { case next, previous }

    /// The display after or before `index` in `DisplayOrder`, wrapping round;
    /// nil with a single display, where there is nowhere to go.
    static func neighbour(of index: Int, count: Int, _ direction: Direction) -> Int? {
        guard count > 1 else { return nil }
        let step = direction == .next ? 1 : count - 1
        return (index + step) % count
    }

    /// `window`'s place in `from`, as the same share of `to`: a window on the
    /// right half of a laptop lands on the right half of a studio display.
    /// Rounded to whole points, and kept inside `to`.
    static func frame(_ window: CGRect, from: CGRect, to: CGRect) -> CGRect {
        guard from.width > 0, from.height > 0 else { return to }
        let rx = (window.minX - from.minX) / from.width
        let ry = (window.minY - from.minY) / from.height
        let w = min(to.width, (window.width / from.width * to.width).rounded())
        let h = min(to.height, (window.height / from.height * to.height).rounded())
        let x = min(max((to.minX + rx * to.width).rounded(), to.minX), to.maxX - w)
        let y = min(max((to.minY + ry * to.height).rounded(), to.minY), to.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

// MARK: - Larger and smaller

enum ResizeStep {

    enum Direction: Equatable, Sendable { case larger, smaller }

    /// The smallest share of the usable area a step leaves a window at.
    static let floor: CGFloat = 0.25

    /// Moves every edge one grid step — 1/24 of the width, 1/12 of the height —
    /// out or in around the window's centre. Larger stops at the usable area's
    /// edges, so a left half grows to the right; smaller stops at a quarter of
    /// the usable area or the window's own minimum, and never grows a window
    /// already under it.
    static func frame(_ window: CGRect, _ direction: Direction, usable: CGRect,
                      minimum: CGSize = .zero) -> CGRect {
        let dx = usable.width / CGFloat(WindowGrid.columns)
        let dy = usable.height / CGFloat(WindowGrid.rows)
        var w: CGFloat, h: CGFloat
        switch direction {
        case .larger:
            w = window.width + 2 * dx
            h = window.height + 2 * dy
        case .smaller:
            let minW = max(usable.width * floor, minimum.width)
            let minH = max(usable.height * floor, minimum.height)
            w = max(window.width - 2 * dx, min(window.width, minW))
            h = max(window.height - 2 * dy, min(window.height, minH))
        }
        let grown = CGRect(x: window.midX - w / 2, y: window.midY - h / 2, width: w, height: h)
        let kept = grown.intersection(usable)
        guard !kept.isNull else { return window }
        return rounded(kept)
    }

    /// Edges rounded, not origin and size, so a step never drifts a pixel.
    private static func rounded(_ r: CGRect) -> CGRect {
        let x0 = r.minX.rounded(), y0 = r.minY.rounded()
        return CGRect(x: x0, y: y0, width: r.maxX.rounded() - x0, height: r.maxY.rounded() - y0)
    }
}

// MARK: - Thirds on a portrait display

/// On a display taller than wide, side-by-side thirds are slivers. Thirds and
/// two-thirds — full-height frames on the 8-column lines — become rows
/// instead; every other frame is kept as drawn.
enum PortraitThirds {
    static func frame(_ frame: GridFrame, usable: CGRect) -> GridFrame {
        guard usable.height > usable.width,
              frame.row == 0, frame.rows == WindowGrid.rows,
              frame.col % 8 == 0, frame.cols % 8 == 0 else { return frame }
        // A third of 24 columns is 8; of 12 rows, 4.
        return GridFrame(col: 0, row: frame.col / 2, cols: WindowGrid.columns, rows: frame.cols / 2)
    }
}
