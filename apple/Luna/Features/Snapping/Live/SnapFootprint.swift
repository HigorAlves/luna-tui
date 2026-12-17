import AppKit
import LunaDesign
import QuartzCore

/// Where the window will land, drawn on the real screen while the palette is
/// open: a rounded rect in the buddy's island colour over the target's rect
/// (`SnapAccent`, read each time it appears: the panel lives outside SwiftUI,
/// so a buddy chosen since is worn the next time it shows).
///
/// One borderless panel that lets every click through, at `.floating` —
/// above the windows the footprint lies over, below the island. It is made
/// the first time there is something to show and let go once the footprint
/// has faded, so an idle Luna holds no panel and no layer for it. The panel
/// covers the one screen the footprint is on, so moving from one zone to the
/// next is a Core Animation glide of one layer, not a window resized per hover.
///
/// What to show is decided by `placement(of:enabled:in:)`, which is pure; the
/// rest is the thin AppKit side.
@MainActor
final class SnapFootprint {

    static let shared = SnapFootprint()

    /// What the panel shows: the screen it covers, y-up as AppKit has it, and
    /// the footprint's rect inside it, in the panel's own y-up space.
    struct Placement: Equatable, Sendable {
        var panel: CGRect
        var box: CGRect
    }

    /// The screen a footprint lies on and where on it, or nil for nothing to
    /// show: no footprint, the footprint turned off in Settings, an empty
    /// rect, or one on no screen. The footprint is y-down like every frame
    /// snapping handles (`SnapPaletteModel.footprint`); the panel is AppKit's.
    nonisolated static func placement(of footprint: CGRect?, enabled: Bool, in desktop: DesktopSpace) -> Placement? {
        guard enabled, let footprint, footprint.width > 0, footprint.height > 0 else { return nil }
        let rect = desktop.flipped(footprint)
        var best: (screen: CGRect, area: CGFloat)?
        for screen in desktop.screens {
            let shared = screen.frame.intersection(rect)
            guard !shared.isNull else { continue }
            let area = shared.width * shared.height
            if area > 0, area > best?.area ?? 0 { best = (screen.frame, area) }
        }
        guard let screen = best?.screen else { return nil }
        return Placement(panel: screen, box: rect.offsetBy(dx: -screen.minX, dy: -screen.minY))
    }

    private let enabled: @MainActor () -> Bool
    private let reduceMotion: @MainActor () -> Bool
    private let desktop: @MainActor () -> DesktopSpace
    private let accent: @MainActor () -> SnapAccent
    private let sleep: @MainActor (Duration) async -> Void

    init(enabled: @escaping @MainActor () -> Bool = { SnapService.shared.showFootprint },
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         desktop: @escaping @MainActor () -> DesktopSpace = { .current },
         accent: @escaping @MainActor () -> SnapAccent = { .of(.shared) },
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.enabled = enabled
        self.reduceMotion = reduceMotion
        self.desktop = desktop
        self.accent = accent
        self.sleep = sleep
    }

    /// The panel, while there is one: from the first footprint shown to the
    /// end of the fade after the last.
    private(set) var panel: NSPanel?
    private var box: CALayer?
    private var hairline: CALayer?
    private var rim: CALayer?
    /// What is shown now; nil while hidden or fading out.
    private var shown: Placement?
    /// Bumped by every show and hide, so a fade-out overtaken by a new
    /// footprint does not take the panel with it.
    private var generation = 0

    /// The footprint's rect in the panel, y-up.
    var boxFrame: CGRect? { box?.frame }
    /// The rim's rect in the footprint's own space: just outside its line.
    var rimFrame: CGRect? { rim?.frame }
    /// The line, its wash and the rim, as they are drawn now.
    var lineColor: CGColor? { box?.borderColor }
    var washColor: CGColor? { box?.backgroundColor }
    var rimColor: CGColor? { rim?.borderColor }

    /// Shows `footprint` — y-down, where the window would land — or hides
    /// the footprint for nil.
    func show(_ footprint: CGRect?) {
        guard let placement = Self.placement(of: footprint, enabled: enabled(), in: desktop()) else {
            hide()
            return
        }
        guard placement != shown else { return }
        generation += 1
        let still = reduceMotion()
        let arriving = shown == nil
        let (panel, box) = made()
        // A move on the same screen glides; arriving, or crossing to another
        // screen, the box is simply there.
        let glides = !still && !arriving && panel.frame == placement.panel
        if panel.frame != placement.panel { panel.setFrame(placement.panel, display: false) }
        CATransaction.begin()
        CATransaction.setDisableActions(!glides)
        CATransaction.setAnimationDuration(Motion.footprint(still))
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        box.frame = placement.box
        hairline?.frame = box.bounds.insetBy(dx: 2, dy: 2)
        rim?.frame = box.bounds.insetBy(dx: -1, dy: -1)
        CATransaction.commit()
        shown = placement
        if arriving {
            paint(accent())
            panel.orderFrontRegardless()
            fade(box, to: 1, still: still)
        }
    }

    private func hide() {
        guard let box, shown != nil else { return }
        shown = nil
        generation += 1
        let still = reduceMotion()
        guard !still else {
            letGo()
            return
        }
        fade(box, to: 0, still: false)
        // Let go once the fade is over. Timed rather than on the animation's
        // completion, which may never come for a panel that is not on screen.
        let fading = generation
        Task { [weak self, sleep] in
            await sleep(.seconds(Motion.footprint(false) + 0.05))
            guard let self, self.generation == fading else { return }
            self.letGo()
        }
    }

    /// The opacity Core Animation fades to, from wherever the fade before it got.
    private func fade(_ layer: CALayer, to opacity: Float, still: Bool) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        CATransaction.commit()
        guard !still else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = opacity
        fade.duration = Motion.footprint(false)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "fade")
    }

    private func letGo() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        box = nil
        hairline = nil
        rim = nil
    }

    // MARK: - The panel

    private func made() -> (NSPanel, CALayer) {
        if let panel, let box { return (panel, box) }
        let panel = FootprintPanel()
        let content = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        let (box, hairline, rim) = Self.layers()
        content.layer?.addSublayer(box)
        panel.contentView = content
        self.panel = panel
        self.box = box
        self.hairline = hairline
        self.rim = rim
        return (panel, box)
    }

    /// The rounded rect: washed in and drawn round, with a hairline of white
    /// just inside the line (the footprint in the Snapping 2 plan's stage)
    /// and a rim just outside it. Coloured by `paint`. `PlanFootprints` draws
    /// each of its boxes with it, so every footprint looks the same.
    static func layers() -> (box: CALayer, hairline: CALayer, rim: CALayer) {
        let box = CALayer()
        box.cornerRadius = 12
        box.cornerCurve = .continuous
        box.borderWidth = 2
        box.opacity = 0
        let hairline = CALayer()
        hairline.cornerRadius = 10
        hairline.cornerCurve = .continuous
        hairline.borderWidth = 1
        hairline.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        box.addSublayer(hairline)
        let rim = CALayer()
        rim.cornerRadius = 13
        rim.cornerCurve = .continuous
        rim.borderWidth = 1
        box.addSublayer(rim)
        return (box, hairline, rim)
    }

    /// The line and its wash in the buddy's island colour, tuned for the
    /// island's black and so bright enough on any dark window; the rim in the
    /// same hue darkened for a light one, where the line alone is too pale
    /// to hold 3:1 against white (`SnapAccent.rimHex`).
    private func paint(_ accent: SnapAccent) {
        Self.paint(accent, box: box, rim: rim)
    }

    static func paint(_ accent: SnapAccent, box: CALayer?, rim: CALayer?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        box?.borderColor = SnapAccent.cgColor(accent.hex, alpha: 0.95)
        box?.backgroundColor = SnapAccent.cgColor(accent.hex, alpha: 0.16)
        rim?.borderColor = SnapAccent.cgColor(accent.rimHex)
        CATransaction.commit()
    }
}

/// Click-through, never key, on every Space and over full-screen apps like
/// the island, one level below it. Shared with `PlanFootprints`.
final class FootprintPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// It lies exactly where the window will, wherever that is.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
