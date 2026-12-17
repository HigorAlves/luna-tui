import AppKit
import CoreGraphics

/// The desktop, in the two ways macOS writes a place on it down.
///
/// AppKit — `NSScreen.frame`, `NSEvent.mouseLocation`, an `NSWindow`'s frame —
/// measures y up from the bottom of the primary screen. The window server and
/// Accessibility — `kCGWindowBounds`, `kAXPosition` — measure it down from that
/// screen's top; x is the same in both. Snapping works in the second
/// (`WindowGrid`, `AccessibilityBridge`, `FrameMemory`), the island and the
/// pointer live in the first, and this is where a value crosses.
///
/// A rect read in the wrong space still lies on a lone screen, only at the
/// wrong height, which is why the mistake is easy to make and hard to see. With
/// a second screen above or below it lies on the wrong display, or on none.
struct DesktopSpace: Equatable, Sendable {

    struct Screen: Equatable, Sendable {
        /// `NSScreen.frame` and `NSScreen.visibleFrame`, y-up as AppKit gives them.
        var frame: CGRect
        var visibleFrame: CGRect
    }

    /// In `NSScreen.screens`' order. The first is the primary screen, the one
    /// both spaces measure from — never the screen the island happens to be on.
    var screens: [Screen]

    /// The desktop as it is now.
    @MainActor static var current: DesktopSpace {
        DesktopSpace(screens: NSScreen.screens.map { Screen(frame: $0.frame, visibleFrame: $0.visibleFrame) })
    }

    // MARK: - Crossing

    /// The same point in the other space. The flip is its own inverse, so this
    /// goes both ways.
    func flipped(_ point: CGPoint) -> CGPoint {
        guard let primary = screens.first else { return point }
        return CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    }

    /// The same rect in the other space.
    func flipped(_ rect: CGRect) -> CGRect {
        guard let primary = screens.first else { return rect }
        return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: - Reading

    /// The usable area — no menu bar, no Dock — of the screen holding the
    /// centre of a window, so a window straddling two displays tiles onto the
    /// one it mostly occupies. In and out in the y-down space `WindowGrid` and
    /// Accessibility share; nil for a window whose centre is on no screen.
    func usableArea(forWindow frame: CGRect) -> CGRect? {
        let centre = flipped(CGPoint(x: frame.midX, y: frame.midY))
        guard let screen = screens.first(where: { $0.frame.contains(centre) }) else { return nil }
        return flipped(screen.visibleFrame)
    }

    /// Every screen's usable area, y-down, in `DisplayOrder`: left to right,
    /// top to bottom where two share a left edge. The order the display keys
    /// walk and a desk counts its displays in — not `NSScreen.screens`', which
    /// puts the primary first wherever it stands.
    var usableAreas: [CGRect] {
        inOrder.map { flipped($0.visibleFrame) }
    }

    /// Where a window is, as an index into `usableAreas`: the screen holding
    /// most of its area, so a display move starts from the display the user
    /// sees it on. Nil for a window on no screen at all.
    func screenIndex(forWindow frame: CGRect) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (i, screen) in inOrder.enumerated() {
            let shared = flipped(screen.frame).intersection(frame)
            guard !shared.isNull else { continue }
            let area = shared.width * shared.height
            if area > 0, area > best?.area ?? 0 { best = (i, area) }
        }
        return best?.index
    }

    /// The screens in `DisplayOrder`, compared y-down like everything snapping does.
    private var inOrder: [Screen] {
        screens.sorted { DisplayOrder.precedes(flipped($0.frame), flipped($1.frame)) }
    }

    /// The frontmost window under the pointer, which is AppKit's, in a list
    /// that is the window server's and runs front to back.
    func window(under pointer: CGPoint,
                among windows: some Sequence<ListedWindow>,
                where accepted: (ListedWindow) -> Bool = { _ in true }) -> ListedWindow? {
        let point = flipped(pointer)
        return windows.first { $0.bounds.contains(point) && accepted($0) }
    }
}

// MARK: - ListedWindow

/// A window as the window server lists it. `bounds` are y-down — already the
/// space Accessibility moves a window in, so snapping takes them as they are.
///
/// Its owner and its place, never its title: a title can be a mail's subject
/// or a document's name, and desks, Fill the rest and parking name a window by
/// its app. There is no field to put one in, so no later code can read it.
struct ListedWindow: Equatable, Sendable {
    var bounds: CGRect
    var pid: pid_t
    var number: CGWindowID
    /// The owning app's name, as the window server writes it: what a chip says.
    var ownerName: String = ""
    /// The window server's layer: 0 for an ordinary window; the Dock, menu
    /// bar extras and panels float above it.
    var layer: Int = 0
}

extension ListedWindow {
    /// One row of `CGWindowListCopyWindowInfo`; nil for a row with no bounds.
    /// Reads the owner's fields and the frame, and nothing else in the row.
    init?(info: [String: Any]) {
        guard let raw = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return nil }
        self.init(bounds: bounds,
                  pid: info[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                  number: info[kCGWindowNumber as String] as? CGWindowID ?? kCGNullWindowID,
                  ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
                  layer: info[kCGWindowLayer as String] as? Int ?? 0)
    }
}

extension CandidateWindow {
    /// A listed window, with what the window server cannot say about its
    /// owner: the bundle ID a desk keys it by, and whether it is a Dock app.
    init(_ listed: ListedWindow, bundleId: String?, isRegularApp: Bool) {
        self.init(pid: listed.pid, windowID: listed.number, bundleId: bundleId, ownerName: listed.ownerName,
                  bounds: listed.bounds, layer: listed.layer, isRegularApp: isRegularApp)
    }
}

extension DraggedWindow {
    /// A window picked up off the screen. Nothing is flipped on the way: the
    /// frame a drag carries is the one `SnapController` remembers and hands
    /// back to Accessibility.
    init(_ listed: ListedWindow) {
        self.init(id: Int(listed.pid), frame: listed.bounds, windowID: listed.number)
    }
}
