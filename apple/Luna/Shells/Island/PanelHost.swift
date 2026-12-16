import AppKit
import LunaDesign
import SwiftUI

// MARK: - IslandPlacement

/// What the island reads off one screen.
struct IslandScreen: Equatable, Sendable {
    /// `NSScreen.frame`, in AppKit's global space.
    var frame: CGRect
    /// `safeAreaInsets.top`: above zero only under a notch.
    var safeAreaTop: CGFloat = 0
    /// The menu bar's two halves beside the notch; nil on a screen without one.
    var auxLeft: CGFloat?
    var auxRight: CGFloat?
    /// `NSScreen.main`, where the island goes when no screen has a notch.
    var isMain = false

    /// The screens as they are now.
    @MainActor static var current: [IslandScreen] {
        let main = NSScreen.main
        return NSScreen.screens.map { screen in
            IslandScreen(frame: screen.frame,
                         safeAreaTop: screen.safeAreaInsets.top,
                         auxLeft: screen.auxiliaryTopLeftArea?.width,
                         auxRight: screen.auxiliaryTopRightArea?.width,
                         isMain: screen == main)
        }
    }
}

/// Where the panel goes and how large the notch is: a function of the screens
/// alone, so a change of screens is the same sum done again.
struct IslandPlacement: Equatable, Sendable {
    /// The screen the island hangs from.
    var screenFrame: CGRect
    /// The panel, at the top centre of that screen.
    var panelFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    /// The screen has a camera housing: the notch is measured, not assumed.
    var hasCamera: Bool

    /// The notched screen, else the main one, else the first — the choice
    /// `IslandGeometry.screen` makes, so the island and its scenes agree.
    /// nil with no screen at all.
    init?(screens: [IslandScreen], panelSize: CGSize = IslandWindowController.panelSize) {
        guard let screen = screens.first(where: { $0.safeAreaTop > 0 })
                ?? screens.first(where: { $0.isMain })
                ?? screens.first else { return nil }
        let f = screen.frame
        screenFrame = f
        panelFrame = CGRect(x: f.midX - panelSize.width / 2, y: f.maxY - panelSize.height,
                            width: panelSize.width, height: panelSize.height)
        notchWidth = IslandWindowController.notchWidth(screenWidth: f.width,
                                                       auxLeft: screen.auxLeft, auxRight: screen.auxRight)
        notchHeight = IslandWindowController.notchHeight(safeAreaTop: screen.safeAreaTop)
        hasCamera = screen.safeAreaTop > 0 && screen.auxLeft != nil && screen.auxRight != nil
    }
}

// MARK: - The panel

/// The island's window: borderless, transparent, over the menu bar on every
/// Space, never moved off the notch by AppKit, and click-through until the
/// pointer is on the island.
final class IslandPanel: NSPanel {
    var notchWidth = IslandConst.notchWidth
    var notchHeight = IslandConst.notchHeight

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = true
    }

    /// Key, so the chat's field can be typed in; never main.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// macOS would push a window out of the menu bar; this one belongs there.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// The island as it is drawn now, in the panel: centred, hanging from the top.
    func currentIslandFrame(nw: CGFloat, nh: CGFloat, state app: IslandState = .shared) -> CGRect {
        let (width, height) = islandSize(mode: app.mode, view: app.view, progress: app.uploadProgress, nw: nw, nh: nh)
        return CGRect(x: (frame.width - width) / 2, y: frame.height - height, width: width, height: height)
    }
}

// MARK: - The island's size

/// The island's width and height for a mode and view, around a notch of
/// `nw` × `nh`: the notch itself hidden, the notch and its two ears closed
/// (`IslandConst.earWidth`), the view's own height open.
func islandSize(mode: IslandMode, view: IslandView, progress: Double = 0,
                nw: CGFloat = IslandConst.notchWidth, nh: CGFloat = IslandConst.notchHeight) -> (CGFloat, CGFloat) {
    switch mode {
    case .hidden: (nw, nh)
    case .compact: (nw + 2 * IslandConst.earWidth, nh)
    case .expanded: (IslandConst.expandedWidth, IslandConst.viewLayouts[view]!.height)
    }
}
