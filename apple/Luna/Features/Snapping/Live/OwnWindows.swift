#if !APPSTORE
import AppKit

/// Luna's own windows (the board and sessions, Settings) under its own
/// snapping. Accessibility can't be asked about them: the question would come
/// back to this app's main thread, which is busy asking. So they are found and
/// framed as `NSWindow`s, the way session tiling frames the Agents window.
@MainActor
enum OwnWindows {
    /// The pid snapping knows Luna's windows by.
    static var pid: Int { Int(ProcessInfo.processInfo.processIdentifier) }

    /// The window server's id for a window's number, or nil. A window never
    /// ordered in numbers itself 0 or below, and on macOS 27 the status item's
    /// window answers 0x1_0000_0000: `CGWindowID(_:)` traps on both.
    nonisolated static func windowID(of number: Int) -> CGWindowID? {
        number > 0 ? CGWindowID(exactly: number) : nil
    }

    static func windowID(of window: NSWindow) -> CGWindowID? { windowID(of: window.windowNumber) }

    /// Whether snapping takes this window: a titled, resizable, visible window
    /// that can be main. The island, the palette, cards and sheets are not.
    static func snappable(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && window.canBecomeMain && !(window is NSPanel)
            && window.styleMask.contains(.titled) && window.styleMask.contains(.resizable)
            && !window.styleMask.contains(.fullScreen) && window.sheetParent == nil
    }

    /// Luna's window in front, when Luna is the frontmost app.
    static func focused() -> DraggedWindow? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
              let window = [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }).first(where: snappable)
                ?? NSApp.orderedWindows.first(where: snappable) else { return nil }
        return DraggedWindow(id: pid, frame: DesktopSpace.current.flipped(window.frame), windowID: windowID(of: window))
    }

    static func window(for dragged: DraggedWindow) -> NSWindow? {
        guard dragged.id == pid else { return nil }
        if let number = dragged.windowID, let w = NSApp.windows.first(where: { snappable($0) && windowID(of: $0) == number }) { return w }
        return [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }).first(where: snappable)
    }

    /// Frames it at `target` (y-down, the space snapping works in), held to
    /// its minimum size; answers where it landed, in the same space.
    static func setFrame(_ target: CGRect, of window: NSWindow) -> CGRect {
        let space = DesktopSpace.current
        var rect = space.flipped(target)
        let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
        if rect.width < minimum.width { rect.size.width = minimum.width }
        if rect.height < minimum.height {
            // Grow downward from the top edge it was given, as AX windows do.
            rect.origin.y -= minimum.height - rect.height
            rect.size.height = minimum.height
        }
        window.setFrame(rect, display: true, animate: false)
        return space.flipped(window.frame)
    }
}
#endif
