import AppKit

/// Where the island is, in global top-left points — the coordinate space
/// scenes use. The island sits at the top centre of the notch screen (or the
/// main one).
@MainActor
enum IslandGeometry {
    /// The screen the island's panel is on. With no notch the island sits
    /// where it was placed while `NSScreen.main` follows the keyboard, and a
    /// scene's buddy would leave from the top of another display.
    static var screen: NSScreen {
        NSApp.windows.lazy.compactMap { $0 as? IslandPanel }.first?.screen
            ?? IslandWindowController.notchScreen() ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Cocoa's y runs up from the bottom of the first screen; ours runs down from its top.
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 900 }

    /// The top centre of the island's screen.
    static var topCenter: CGPoint {
        let f = screen.frame
        return CGPoint(x: f.midX, y: mainHeight - f.maxY)
    }

    /// The island's screen, in global top-left points.
    static func screenRect() -> CGRect {
        let f = screen.frame
        return CGRect(x: f.minX, y: mainHeight - f.maxY, width: f.width, height: f.height)
    }

    /// The notch (or where it would be).
    static func notch(state s: IslandState = .shared) -> CGRect {
        let c = topCenter
        return CGRect(x: c.x - s.notchWidth / 2, y: c.y, width: s.notchWidth, height: s.notchHeight)
    }

    /// Where the buddy sits at home: the compact island's left ear.
    static func home(state s: IslandState = .shared) -> CGPoint {
        let c = topCenter
        let (cx, cy, _, _) = botPosition(mode: .compact, view: s.view, islandW: s.notchWidth + 2 * IslandConst.earWidth, islandH: s.notchHeight, uploadProgress: 0)
        return CGPoint(x: c.x - (s.notchWidth + 2 * IslandConst.earWidth) / 2 + cx, y: c.y + cy)
    }

    /// The island opened as a stage (`IslandView.scene`).
    static func stageIsland() -> CGRect {
        let c = topCenter, w = IslandConst.expandedWidth, h = IslandConst.viewLayouts[.scene]!.height
        return CGRect(x: c.x - w / 2, y: c.y, width: w, height: h)
    }

    /// Idle life: where the open island's buddy already sits when the
    /// island has nothing to show, and the little room around it.
    static func idleStage(state s: IslandState = .shared, director: SceneDirector = .shared) -> (stage: IslandStage, home: CGPoint) {
        let c = topCenter
        let (w, h) = islandSize(mode: .expanded, view: .empty, progress: 0, nw: s.notchWidth, nh: s.notchHeight)
        let (cx, cy, d, _) = botPosition(mode: .expanded, view: .empty, islandW: w, islandH: h, uploadProgress: 0)
        let island = CGRect(x: c.x - w / 2, y: c.y, width: w, height: h)
        let home = CGPoint(x: island.minX + cx, y: island.minY + cy)
        let floor = home.y + SceneActor.footRatio(s.buddySettings.buddy) * d
        let box = CGRect(x: home.x - d, y: island.minY + 30, width: d * 2, height: floor - island.minY - 30)
        return (IslandStage(box: box, size: d, clip: island, pointer: { director.pointer() }), home)
    }

    /// The room a scene has inside the open island: below the notch, inside its sides.
    static func stageBox() -> CGRect {
        let r = stageIsland()
        return CGRect(x: r.minX + 24, y: r.minY + 40, width: r.width - 48, height: r.height - 54)
    }

    /// The island opened as a stage, as a scene sees it.
    static func sceneStage(director: SceneDirector = .shared) -> IslandStage {
        IslandStage(box: stageBox(), clip: stageIsland(), pointer: { director.pointer() })
    }
}
