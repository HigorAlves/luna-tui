import Foundation
import CoreGraphics
import AppKit

/// A display, in global top-left points (the coordinate space window frames use).
struct SceneDisplay: Equatable {
    let id: Int
    let frame: CGRect
    /// The part not under the menu bar or the Dock.
    let visible: CGRect
    /// The display with the notch and the island: scenes start and end there.
    let hasIsland: Bool
}

/// Another app's window: where it is, never what is in it.
struct SceneWindow: Equatable {
    let id: Int
    let frame: CGRect
}

/// A horizontal stretch a buddy can stand on: a window's top, the floor.
struct Ledge: Equatable {
    let x0: CGFloat, x1: CGFloat, y: CGFloat
    var window: Int? = nil
    var length: CGFloat { x1 - x0 }
}

/// The desktop as scenes see it — displays, window frames front to back, the
/// pointer — and the questions scenes ask of it. Ported from scenes.js.
struct SceneWorld: Equatable {
    var displays: [SceneDisplay]
    /// Front to back, as CGWindowList gives them.
    var windows: [SceneWindow]
    var pointer: CGPoint

    /// Window tops a buddy can stand on: the parts no window in front covers,
    /// below the menu bar, at least `minLength` long.
    func ledges(minLength: CGFloat) -> [Ledge] {
        var out: [Ledge] = []
        for (i, w) in windows.enumerated() {
            let y = w.frame.minY
            guard let d = display(at: CGPoint(x: w.frame.midX, y: y + 1)), y > d.visible.minY + 20, y < d.visible.maxY - 40 else { continue }
            var segs = [(w.frame.minX + 10, w.frame.maxX - 10)]
            for o in windows[..<i] where y > o.frame.minY - 4 && y < o.frame.maxY {
                segs = subtract(segs, o.frame.minX, o.frame.maxX)
            }
            for (a, b) in segs {
                let a = max(a, d.frame.minX + 8), b = min(b, d.frame.maxX - 8)
                if b - a >= minLength { out.append(Ledge(x0: a, x1: b, y: y, window: w.id)) }
            }
        }
        return out
    }

    private func subtract(_ segs: [(CGFloat, CGFloat)], _ a: CGFloat, _ b: CGFloat) -> [(CGFloat, CGFloat)] {
        var r: [(CGFloat, CGFloat)] = []
        for (p, q) in segs {
            if b <= p || a >= q { r.append((p, q)); continue }
            if a > p { r.append((p, a)) }
            if b < q { r.append((b, q)) }
        }
        return r
    }

    /// The floor of a display: the bottom of its usable area, above the Dock.
    func floor(_ d: SceneDisplay) -> Ledge { Ledge(x0: d.visible.minX + 40, x1: d.visible.maxX - 40, y: d.visible.maxY) }

    /// The Dock's top, approximated as the middle of the floor of the display with the island.
    func dock() -> Ledge {
        let d = displays.first(where: \.hasIsland) ?? displays[0]
        let w = min(d.visible.width * 0.45, 760)
        return Ledge(x0: d.visible.midX - w / 2, x1: d.visible.midX + w / 2, y: d.visible.maxY)
    }

    /// Everything a falling buddy can land on.
    func surfaces() -> [Ledge] { ledges(minLength: 20) + displays.map(floor) }

    /// The first surface at or below `y` at `x`; a display's floor if nothing else.
    func ground(x: CGFloat, from y: CGFloat) -> CGFloat { ground(x: x, from: y, on: surfaces()) }

    /// The same over surfaces already worked out: `surfaces()` weighs every
    /// window against every one in front of it, and the ground is asked for
    /// every frame.
    func ground(x: CGFloat, from y: CGFloat, on surfaces: [Ledge]) -> CGFloat {
        var best = CGFloat.infinity
        for s in surfaces where x >= s.x0 && x <= s.x1 && s.y >= y - 1 && s.y < best { best = s.y }
        if best.isFinite { return best }
        let d = display(at: CGPoint(x: x, y: max(y, 0))) ?? nearestDisplay(to: CGPoint(x: x, y: y))
        return d.visible.maxY
    }

    /// Windows with room on both sides to pass behind.
    func covers(size: CGFloat) -> [SceneWindow] {
        windows.filter { w in
            guard let d = display(at: CGPoint(x: w.frame.midX, y: w.frame.midY)) else { return false }
            return w.frame.minX - size * 1.3 > d.frame.minX && w.frame.maxX + size * 1.3 < d.frame.maxX && w.frame.height > size * 1.6
        }
    }

    func display(at p: CGPoint) -> SceneDisplay? { displays.first { $0.frame.contains(p) } }

    func nearestDisplay(to p: CGPoint) -> SceneDisplay {
        displays.min { hypot($0.frame.midX - p.x, $0.frame.midY - p.y) < hypot($1.frame.midX - p.x, $1.frame.midY - p.y) } ?? displays[0]
    }

    /// `p` kept inside the usable area of its display, `margin` from the edges.
    func clamp(_ p: CGPoint, margin: CGFloat) -> CGPoint {
        let d = display(at: p) ?? nearestDisplay(to: p)
        let v = d.visible
        return CGPoint(x: min(max(p.x, v.minX + margin), v.maxX - margin), y: min(max(p.y, v.minY + margin), v.maxY - margin))
    }
}

/// Reads the real desktop. Window frames come from CGWindowList, which gives
/// bounds and owner without Screen Recording permission; titles and content
/// are never asked for.
@MainActor
enum SceneWorldReader {

    /// The window list, front to back: the one costly thing read here, so
    /// each caller reads it once and shares it. Tests stand in for it and count.
    static var windowInfo: () -> [[String: Any]] = {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    static func read() -> SceneWorld { world(from: windowInfo()) }

    /// The desktop around a window list already read.
    static func world(from info: [[String: Any]]) -> SceneWorld {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 900
        // The island lives on the notch screen, or on the main one when there is none.
        let islandScreen = IslandWindowController.notchScreen() ?? NSScreen.main
        let screens = NSScreen.screens.map { s in (frame: s.frame, visible: s.visibleFrame, hasNotch: s == islandScreen) }
        let mouse = NSEvent.mouseLocation
        return SceneWorld(displays: displays(screens: screens, mainHeight: mainHeight),
                          windows: windows(from: info, ownPID: ProcessInfo.processInfo.processIdentifier),
                          pointer: CGPoint(x: mouse.x, y: mainHeight - mouse.y))
    }

    /// Cocoa screen frames (bottom-left origin, y up) as top-left displays.
    /// `hasNotch` marks the island's screen; without one, the first has the island.
    nonisolated static func displays(screens: [(frame: CGRect, visible: CGRect, hasNotch: Bool)], mainHeight: CGFloat) -> [SceneDisplay] {
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height) }
        let islandIndex = screens.firstIndex { $0.hasNotch } ?? 0
        return screens.enumerated().map { i, s in
            SceneDisplay(id: i + 1, frame: flip(s.frame), visible: flip(s.visible), hasIsland: i == islandIndex)
        }
    }

    /// Ordinary, visible windows of other apps, front to back.
    nonisolated static func windows(from info: [[String: Any]], ownPID: Int32) -> [SceneWindow] {
        info.compactMap { w in
            guard (w["kCGWindowLayer"] as? Int) == 0,
                  let pid = w["kCGWindowOwnerPID"] as? Int, pid != Int(ownPID),
                  (w["kCGWindowAlpha"] as? Double ?? 1) > 0.01,
                  let b = w["kCGWindowBounds"] as? [String: Any],
                  let x = (b["X"] as? NSNumber)?.doubleValue, let y = (b["Y"] as? NSNumber)?.doubleValue,
                  let width = (b["Width"] as? NSNumber)?.doubleValue, let height = (b["Height"] as? NSNumber)?.doubleValue,
                  width >= 120, height >= 80
            else { return nil }
            return SceneWindow(id: w["kCGWindowNumber"] as? Int ?? 0, frame: CGRect(x: x, y: y, width: width, height: height))
        }
    }
}
