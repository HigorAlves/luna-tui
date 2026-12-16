import Foundation
import CoreGraphics

/// A display as desks see it, y-down like every frame snapping handles: its
/// whole frame (which display holds a window, and the shape) and its usable
/// area (what a window's share is a share of).
struct DeskScreen: Equatable, Sendable {
    var frame: CGRect
    var usable: CGRect
    /// What macOS calls it — "Studio Display" — for Up next to say which
    /// one connected. Never part of a desk's shape: a name is not a place.
    var name = ""
}

/// The connected displays as one string, so a desk can say which set it was
/// saved on and Up next can offer it when that set connects again.
enum DisplayShape {
    /// `"1512x982@0,0|2560x1440@1512,-458"`: each display's size and place, in
    /// `DisplayOrder`, so the order macOS lists them in does not matter.
    static func signature(_ frames: [CGRect]) -> String {
        DisplayOrder.sorted(frames)
            .map { "\(Int($0.width))x\(Int($0.height))@\(Int($0.minX)),\(Int($0.minY))" }
            .joined(separator: "|")
    }
}

/// The windows on screen as a desk keeps them: by app and order within the
/// app, never by title, and as shares of a display rather than points, so a
/// desk still fits after a resolution change.
struct DeskSnapshot: Equatable, Sendable {

    struct Window: Equatable, Sendable {
        var bundleId: String
        var appName: String
        var orderInApp: Int
        var displayIndex: Int
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        /// The window server's number for it, in memory only: what the
        /// windows held before focus are matched by first. Never saved — a
        /// desk's records have no field for it, and a number means nothing
        /// once its app relaunches — so a saved desk's windows have none.
        var windowID: CGWindowID? = nil
    }

    var displayShape: String
    var windows: [Window]

    /// The ordinary windows of regular apps in `listed` (front to back), each
    /// on the display holding its centre. Windows on no display, and apps with
    /// no bundle to find them by again, are left out.
    static func capture(_ listed: [CandidateWindow], screens: [DeskScreen]) -> DeskSnapshot {
        let ordered = DeskMatcher.ordered(screens)
        var seen: [String: Int] = [:]
        var windows: [Window] = []
        for w in listed {
            guard w.layer == 0, w.isRegularApp, let bundle = w.bundleId else { continue }
            let centre = CGPoint(x: w.bounds.midX, y: w.bounds.midY)
            guard let index = ordered.firstIndex(where: { $0.frame.contains(centre) }) else { continue }
            let usable = ordered[index].usable
            guard usable.width > 0, usable.height > 0 else { continue }
            let order = seen[bundle, default: 0]
            seen[bundle] = order + 1
            windows.append(Window(bundleId: bundle, appName: w.ownerName, orderInApp: order, displayIndex: index,
                                  x: (w.bounds.minX - usable.minX) / usable.width,
                                  y: (w.bounds.minY - usable.minY) / usable.height,
                                  w: w.bounds.width / usable.width,
                                  h: w.bounds.height / usable.height,
                                  windowID: w.windowID))
        }
        return DeskSnapshot(displayShape: DisplayShape.signature(screens.map(\.frame)), windows: windows)
    }
}

/// Pairs a saved desk with the windows open now.
enum DeskMatcher {

    struct Move: Equatable, Sendable {
        var pid: pid_t
        var windowID: CGWindowID
        /// Where the window is now, which is how Accessibility finds it again.
        var current: CGRect
        var target: CGRect
    }

    struct Plan: Equatable, Sendable {
        var moves: [Move]
        /// Bundles the desk has windows of and nothing open has: the apps to
        /// open when the desk says so. In the desk's order, each once.
        var missingApps: [String]
        /// The saved windows nothing open takes — their app is missing, or
        /// has fewer windows than the desk — in the desk's order: what a
        /// put-back reports it could not place.
        var unmatched: [DeskSnapshot.Window] = []
    }

    /// A saved window known by its number — the windows held before focus —
    /// goes to that window, wherever its app lists it now: front to back
    /// changes as windows are used. Every other goes to the n-th open window
    /// of the same app, front to back, among those no number took; a saved
    /// window with no n-th window to take it is skipped. Displays match by
    /// index in `DisplayOrder`, so a desk saved on more displays than are
    /// connected lands on the last one there is.
    static func plan(_ snapshot: DeskSnapshot, running: [CandidateWindow], screens: [DeskScreen]) -> Plan {
        let ordered = ordered(screens)
        guard !ordered.isEmpty else { return Plan(moves: [], missingApps: []) }
        var open: [String: [CandidateWindow]] = [:]
        for w in running where w.layer == 0 {
            guard let bundle = w.bundleId else { continue }
            open[bundle, default: []].append(w)
        }
        let saved = snapshot.windows
        // First the numbered: each takes its own window, if it is still open.
        var byNumber: [Int: CandidateWindow] = [:]
        var claimed: Set<CGWindowID> = []
        for (i, window) in saved.enumerated() {
            guard let id = window.windowID, !claimed.contains(id),
                  let found = open[window.bundleId]?.first(where: { $0.windowID == id }) else { continue }
            byNumber[i] = found
            claimed.insert(id)
        }
        var moves: [Move] = []
        var missing: [String] = []
        var unmatched: [DeskSnapshot.Window] = []
        for (i, window) in saved.enumerated() {
            guard let windows = open[window.bundleId] else {
                if !missing.contains(window.bundleId) { missing.append(window.bundleId) }
                unmatched.append(window)
                continue
            }
            let taking: CandidateWindow
            if let found = byNumber[i] {
                taking = found
            } else {
                // Its place among the app's saved windows no number placed,
                // among the app's open windows no number took.
                let before = saved.indices.filter {
                    byNumber[$0] != nil && saved[$0].bundleId == window.bundleId && saved[$0].orderInApp < window.orderInApp
                }.count
                let free = windows.filter { !claimed.contains($0.windowID) }
                let rank = window.orderInApp - before
                guard free.indices.contains(rank) else {
                    unmatched.append(window)
                    continue
                }
                taking = free[rank]
            }
            let usable = ordered[min(max(window.displayIndex, 0), ordered.count - 1)].usable
            let target = CGRect(x: (usable.minX + window.x * usable.width).rounded(),
                                y: (usable.minY + window.y * usable.height).rounded(),
                                width: (window.w * usable.width).rounded(),
                                height: (window.h * usable.height).rounded())
            moves.append(Move(pid: taking.pid, windowID: taking.windowID, current: taking.bounds, target: target))
        }
        return Plan(moves: moves, missingApps: missing, unmatched: unmatched)
    }

    /// `screens` in `DisplayOrder`, by their whole frames.
    static func ordered(_ screens: [DeskScreen]) -> [DeskScreen] {
        screens.sorted { DisplayOrder.precedes($0.frame, $1.frame) }
    }
}
