import Foundation
import CoreGraphics

/// The space a snap leaves, in grid frames: what Fill the rest offers to put
/// another window into.
///
/// Only a rest that is whole rectangles is offered. A full-height frame leaves
/// the columns either side, a full-width one the rows above and below, a
/// quarter the other three quarters; anything else leaves an L-shape or a
/// ring, which no single window fills, so nothing is offered.
enum FillPlan {

    static func gaps(after frame: GridFrame) -> [GridFrame] {
        let cols = WindowGrid.columns, rows = WindowGrid.rows
        let fullHeight = frame.row == 0 && frame.rows == rows
        let fullWidth = frame.col == 0 && frame.cols == cols

        switch (fullHeight, fullWidth) {
        case (true, true):
            return []
        case (true, false):
            let end = frame.col + frame.cols
            return [
                frame.col > 0 ? GridFrame(col: 0, row: 0, cols: frame.col, rows: rows) : nil,
                end < cols ? GridFrame(col: end, row: 0, cols: cols - end, rows: rows) : nil,
            ].compactMap { $0 }
        case (false, true):
            let end = frame.row + frame.rows
            return [
                frame.row > 0 ? GridFrame(col: 0, row: 0, cols: cols, rows: frame.row) : nil,
                end < rows ? GridFrame(col: 0, row: end, cols: cols, rows: rows - end) : nil,
            ].compactMap { $0 }
        case (false, false):
            let half = (cols: cols / 2, rows: rows / 2)
            guard frame.cols == half.cols, frame.rows == half.rows,
                  frame.col % half.cols == 0, frame.row % half.rows == 0 else { return [] }
            // The other three quarters, in reading order.
            let quarters = [(0, 0), (half.cols, 0), (0, half.rows), (half.cols, half.rows)]
                .map { GridFrame(col: $0.0, row: $0.1, cols: half.cols, rows: half.rows) }
            return quarters.filter { $0 != frame }
        }
    }
}

// MARK: - Which windows could fill it

/// A window as Fill the rest sees it: who owns it and where it is. Built from
/// the window server's owner fields; there is no title, so none can be shown.
struct CandidateWindow: Equatable, Sendable {
    var pid: pid_t
    var windowID: CGWindowID
    var bundleId: String?
    var ownerName: String
    /// y-down, like every frame snapping handles.
    var bounds: CGRect
    /// The window server's layer: 0 is an ordinary document window.
    var layer: Int
    /// Whether the owner is an app with a Dock icon, not an agent or a helper.
    var isRegularApp: Bool = true
}

/// A window Fill the rest offers, and the name its chip shows.
struct FillCandidate: Equatable, Sendable {
    var window: CandidateWindow
    /// The app's name, numbered from its second window on ("Safari 2").
    var name: String
}

enum FillCandidates {

    /// Chips fit one row and are keyed 1 to 4.
    static let limit = 4

    /// The ordinary windows of regular apps whose centre is on `screen`, other
    /// than the one just snapped, front to back as the window server lists
    /// them.
    static func list(_ windows: [CandidateWindow], screen: CGRect, excluding snapped: CGWindowID) -> [FillCandidate] {
        var seen: [pid_t: Int] = [:]
        var out: [FillCandidate] = []
        for w in windows where out.count < limit {
            guard w.windowID != snapped, w.layer == 0, w.isRegularApp,
                  screen.contains(CGPoint(x: w.bounds.midX, y: w.bounds.midY)) else { continue }
            let n = seen[w.pid, default: 0] + 1
            seen[w.pid] = n
            out.append(FillCandidate(window: w, name: n == 1 ? w.ownerName : "\(w.ownerName) \(n)"))
        }
        return out
    }
}
