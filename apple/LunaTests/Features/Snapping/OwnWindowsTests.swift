#if !APPSTORE
import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// Luna's own windows take its snapping shortcuts: a titled, resizable
/// window is snapped as an `NSWindow`; the island's panels never are.
@MainActor
@Suite(.tags(.ui))
struct OwnWindowsTests {
    @Test func onlyTitledResizableWindowsAreSnapped() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1100, height: 700),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        #expect(OwnWindows.snappable(window))
        let fixed = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        fixed.orderFrontRegardless()
        defer { fixed.orderOut(nil) }
        #expect(!OwnWindows.snappable(fixed), "a window that can't resize is left alone")
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        #expect(!OwnWindows.snappable(panel), "the island and its cards are panels")
    }

    /// Not every window's number is a window server id: one never ordered in
    /// numbers itself 0 or below, and on macOS 27 the menu bar's status item
    /// window answers 0x1_0000_0000, past `CGWindowID`. Converting either
    /// must not trap: every snapping shortcut and the drag to the notch look
    /// Luna's windows up by it (0.2.0-beta.3 crashed there).
    @Test func aWindowWithNoNumberHasNoID() {
        #expect(OwnWindows.windowID(of: -1) == nil)
        #expect(OwnWindows.windowID(of: 0) == nil)
        #expect(OwnWindows.windowID(of: 0x1_0000_0000) == nil, "the status item's window on macOS 27")
        #expect(OwnWindows.windowID(of: 4242) == 4242)
    }

    @Test func lookingUpADraggedWindowSkipsWindowsWithNoNumber() {
        let unshown = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .resizable],
                               backing: .buffered, defer: true)
        #expect(unshown.windowNumber <= 0, "a deferred window never ordered in has no device")
        let dragged = DraggedWindow(id: OwnWindows.pid, frame: .zero, windowID: 987_654)
        _ = OwnWindows.window(for: dragged)
        _ = OwnWindows.focused()
        withExtendedLifetime(unshown) {}
    }

    @Test func aFrameIsHeldToTheWindowsMinimum() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.contentMinSize = NSSize(width: 1100, height: 680)
        let space = DesktopSpace.current
        let target = space.flipped(NSRect(x: 0, y: 0, width: 600, height: 400))
        let landed = OwnWindows.setFrame(target, of: window)
        #expect(window.frame.width >= 1100 && window.contentLayoutRect.height >= 679)
        #expect(landed == space.flipped(window.frame))
    }
}
#endif
