import AppKit
import SwiftUI

/// The transparent windows a scene is drawn in, present only while a scene
/// plays: one per screen for a desktop scene, one on the island's screen for
/// a scene inside it. Desktop scenes sit just above the menu bar and under
/// the island, so the buddy comes out from under the notch; island scenes
/// sit above the island. The windows let every click through except over the
/// buddy, its shoo button and its card.
@MainActor
final class SceneOverlayController {
    static let shared = SceneOverlayController()

    private var panels: [ScenePanel] = []
    private var interactive = false

    /// Above the menu bar, under the island (`mainMenu + 3`).
    static let desktopLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
    /// Above the island, for scenes played inside it.
    static let islandLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 5)

    var isShowing: Bool { !panels.isEmpty }

    /// One panel on each of `screens`, the director's, in global top-left
    /// points. A panel is kept for the whole scene even where nothing is
    /// drawn yet, so the buddy can cross to it; its view sleeps until then.
    func show(above island: Bool, screens: [CGRect], director: SceneDirector) {
        hide()
        guard !HookServer.isTestHost else { return }
        let mainHeight = IslandGeometry.mainHeight
        for (i, s) in screens.enumerated() {
            // Back to Cocoa's frame, y up from the bottom of the first screen.
            let f = CGRect(x: s.minX, y: mainHeight - s.maxY, width: s.width, height: s.height)
            let panel = ScenePanel(contentRect: f)
            panel.level = island ? Self.islandLevel : Self.desktopLevel
            let host = NSHostingView(rootView: SceneOverlayView(director: director, screen: i, origin: s.origin).lunaEnvironment())
            host.frame = CGRect(origin: .zero, size: f.size)
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(f, display: false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        interactive = false
    }

    func hide() {
        for p in panels { p.orderOut(nil); p.contentView = nil }
        panels.removeAll()
    }

    /// Takes the mouse only where the scene wants it.
    func setInteractive(_ on: Bool) {
        guard on != interactive else { return }
        interactive = on
        for p in panels { p.ignoresMouseEvents = !on }
    }
}

/// A borderless, clear, non-activating panel on every Space, over full-screen apps.
final class ScenePanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
