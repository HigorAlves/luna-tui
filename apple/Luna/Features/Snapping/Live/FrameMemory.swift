import Foundation
import CoreGraphics

/// Remembers what a window looked like before it was first snapped, so
/// `restore` can put it back.
///
/// Only the **first** frame before a run of snaps is kept. Snapping left, then
/// right, then restoring must return the window to the size it had before any
/// of it — recording every snap would make restore mean "undo one step", which
/// is a different and much less useful feature. Magnet calls this
/// `restoreToOriginalSize`.
///
/// Kept per window (`WindowKey`), not per app: two windows of one app each
/// restore to their own frame and undo their own moves.
///
/// Deliberately in memory only. A remembered frame is meaningless once the
/// window is gone, and window identity does not survive a relaunch of either
/// app, so persisting it would mean restoring windows to frames that belonged to
/// something else.
///
/// Undo is the other feature: every move pushes the frame it left, and ⌃⌥Z
/// walks back one move at a time. It is kept apart from the original so restore
/// keeps its meaning.
@MainActor
final class FrameMemory {

    private var original: [WindowKey: CGRect] = [:]
    private var history: [WindowKey: [CGRect]] = [:]

    /// Moves of one window undo can walk back.
    static let undoDepth = 20

    /// Records `frame` as the window's pre-snap state, if nothing is recorded
    /// yet. Calling this again while the window is still snapped is a no-op.
    func remember(_ frame: CGRect, for window: WindowKey) {
        guard original[window] == nil else { return }
        original[window] = frame
    }

    /// The frame to restore to, if there is one. Restoring clears the memory, so
    /// the next snap records a fresh original.
    func restore(for window: WindowKey) -> CGRect? {
        guard let frame = original[window] else { return nil }
        original[window] = nil
        return frame
    }

    /// Whether this window has something to go back to.
    func hasOriginal(for window: WindowKey) -> Bool { original[window] != nil }

    // MARK: - Undo

    /// Records the frame a window is about to leave. The oldest move goes once
    /// a window has `undoDepth` of them.
    func pushUndo(_ frame: CGRect, for window: WindowKey) {
        var moves = history[window, default: []]
        moves.append(frame)
        if moves.count > Self.undoDepth { moves.removeFirst(moves.count - Self.undoDepth) }
        history[window] = moves
    }

    /// The frame before the last move, taken off the history; nil when there
    /// is nothing to undo.
    func popUndo(for window: WindowKey) -> CGRect? {
        guard var moves = history[window], let last = moves.popLast() else { return nil }
        history[window] = moves.isEmpty ? nil : moves
        return last
    }

    /// Drops a window's memory: when a linked window closes (the only windows
    /// whose closing Luna hears), or its app quits (`SnapController.forget`,
    /// `forgetApp`). Another window's stays until its app quits: a window
    /// number is not given to another window while Luna runs.
    func forget(_ window: WindowKey) {
        original[window] = nil
        history[window] = nil
    }

    func forgetAll() {
        original.removeAll()
        history.removeAll()
    }

    var count: Int { original.count }
}
