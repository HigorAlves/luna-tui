import AppKit
import LunaDesign
import QuartzCore

/// Where every window of a Luna Action's plan will land, drawn on the real
/// screen while the plan is previewed: one footprint per moving window, each
/// with its app's name, in the buddy's island colour (`SnapAccent`, read at
/// each show, as `SnapFootprint` does).
///
/// It wears `SnapFootprint`'s look — the same panel class and box layers — so
/// a plan's footprints read as the palette's do. One panel per screen a
/// footprint touches, made at the first show and let go once the last has
/// faded: an idle Luna holds no panel and no layer for it. A box that stays
/// across two shows (a new answer to the planner's question) glides to its
/// new rect.
///
/// Which screen holds which box is decided by `placements(of:in:)`, which is
/// pure; the rest is the thin AppKit side.
@MainActor
final class PlanFootprints {

    static let shared = PlanFootprints()

    /// A window's landing rect, y-down like every frame snapping handles, and
    /// the app whose window it is.
    struct Footprint: Equatable, Sendable {
        var rect: CGRect
        var label: String
    }

    /// A footprint inside its panel, in the panel's own y-up space.
    struct Box: Equatable, Sendable {
        var rect: CGRect
        var label: String
    }

    /// One panel's share: the screen it covers, y-up as AppKit has it, and its boxes.
    struct Placement: Equatable, Sendable {
        var panel: CGRect
        var boxes: [Box]
    }

    /// The footprints grouped by the screen holding most of each, in the
    /// desktop's screen order and, within a screen, the plan's order. A
    /// footprint on no screen, or an empty one, is dropped.
    nonisolated static func placements(of footprints: [Footprint], in desktop: DesktopSpace) -> [Placement] {
        var byScreen: [CGRect: [Box]] = [:]
        for footprint in footprints {
            guard let one = SnapFootprint.placement(of: footprint.rect, enabled: true, in: desktop) else { continue }
            byScreen[one.panel, default: []].append(Box(rect: one.box, label: footprint.label))
        }
        return desktop.screens.compactMap { screen in
            byScreen[screen.frame].map { Placement(panel: screen.frame, boxes: $0) }
        }
    }

    private let reduceMotion: @MainActor () -> Bool
    private let desktop: @MainActor () -> DesktopSpace
    private let accent: @MainActor () -> SnapAccent
    private let sleep: @MainActor (Duration) async -> Void

    init(reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         desktop: @escaping @MainActor () -> DesktopSpace = { .current },
         accent: @escaping @MainActor () -> SnapAccent = { .of(.shared) },
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.reduceMotion = reduceMotion
        self.desktop = desktop
        self.accent = accent
        self.sleep = sleep
    }

    /// One box's layers: `SnapFootprint.layers()` and the app's name in its corner.
    private struct BoxLayers {
        var box: CALayer
        var hairline: CALayer
        var rim: CALayer
        var tag: CALayer
        var name: CATextLayer
    }

    /// A panel with the boxes it shows now.
    private struct Shown {
        var panel: FootprintPanel
        var boxes: [BoxLayers]
    }

    private var shown: [Shown] = []
    /// Bumped by every show and hide, so a fade-out overtaken by a new plan
    /// does not take its panels with it.
    private var generation = 0

    /// The panels, in screen order, from the first show to the end of the
    /// fade after `hide()`.
    var panels: [NSPanel] { shown.map(\.panel) }

    // Test seams: the boxes across every panel, in the order shown.
    private var allBoxes: [BoxLayers] { shown.flatMap(\.boxes) }
    private func box(at index: Int) -> BoxLayers? {
        let boxes = allBoxes
        return boxes.indices.contains(index) ? boxes[index] : nil
    }
    func lineColor(at index: Int) -> CGColor? { box(at: index)?.box.borderColor }
    func washColor(at index: Int) -> CGColor? { box(at: index)?.box.backgroundColor }
    func rimColor(at index: Int) -> CGColor? { box(at: index)?.rim.borderColor }
    var boxFrames: [CGRect] { allBoxes.map(\.box.frame) }
    var labels: [String] { allBoxes.compactMap { $0.name.string as? String } }

    /// Shows the plan's footprints, or hides them all for none.
    func show(_ footprints: [Footprint]) {
        let placements = Self.placements(of: footprints, in: desktop())
        guard !placements.isEmpty else {
            hide()
            return
        }
        generation += 1
        let still = reduceMotion()
        let accent = accent()
        var kept: [Shown] = []
        for placement in placements {
            // A screen already showing footprints keeps its panel, so its
            // boxes can glide; one no longer touched lets its panel go below.
            var entry = shown.first { $0.panel.frame == placement.panel } ?? made(on: placement.panel)
            entry.boxes = lay(placement.boxes, over: entry.boxes, in: entry.panel, accent: accent, still: still)
            kept.append(entry)
        }
        for old in shown where !kept.contains(where: { $0.panel === old.panel }) { letGo(old) }
        shown = kept
    }

    /// Fades every footprint and lets go of the panels, at once under Reduce Motion.
    func hide() {
        guard !shown.isEmpty else { return }
        generation += 1
        let still = reduceMotion()
        guard !still else {
            shown.forEach(letGo)
            shown = []
            return
        }
        for box in allBoxes { fade(box.box, to: 0, still: false) }
        // Let go once the fade is over. Timed rather than on the animation's
        // completion, which may never come for a panel that is not on screen.
        let fading = generation
        Task { [weak self, sleep] in
            await sleep(.seconds(Motion.footprint(false) + 0.05))
            guard let self, self.generation == fading else { return }
            self.shown.forEach(self.letGo)
            self.shown = []
        }
    }

    // MARK: - The boxes

    /// `boxes` drawn in a panel over the layers it had: a layer kept glides to
    /// its new rect, a new one fades in, one left over goes.
    private func lay(_ boxes: [Box], over old: [BoxLayers], in panel: FootprintPanel,
                     accent: SnapAccent, still: Bool) -> [BoxLayers] {
        var layers: [BoxLayers] = []
        for (i, box) in boxes.enumerated() {
            let arriving = i >= old.count
            let layer = arriving ? madeBox(in: panel) : old[i]
            SnapFootprint.paint(accent, box: layer.box, rim: layer.rim)
            CATransaction.begin()
            CATransaction.setDisableActions(still || arriving)
            CATransaction.setAnimationDuration(Motion.footprint(still))
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            layer.box.frame = box.rect
            layer.hairline.frame = layer.box.bounds.insetBy(dx: 2, dy: 2)
            layer.rim.frame = layer.box.bounds.insetBy(dx: -1, dy: -1)
            CATransaction.commit()
            label(layer, box.label, accent: accent)
            if arriving || layer.box.opacity < 1 { fade(layer.box, to: 1, still: still) }
            layers.append(layer)
        }
        for extra in old.dropFirst(boxes.count) { extra.box.removeFromSuperlayer() }
        return layers
    }

    /// The app's name in a pill inside the box's top-left corner, in the
    /// highlight with the theme's on-accent text, so it reads over any window.
    private func label(_ layer: BoxLayers, _ text: String, accent: SnapAccent) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let pad = CGSize(width: 8, height: 3)
        let tag = CGSize(width: ceil(size.width) + pad.width * 2, height: ceil(size.height) + pad.height * 2)
        let inset: CGFloat = 10
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.tag.frame = CGRect(x: inset, y: layer.box.bounds.height - inset - tag.height,
                                 width: min(tag.width, max(0, layer.box.bounds.width - inset * 2)), height: tag.height)
        layer.tag.backgroundColor = SnapAccent.cgColor(accent.hex, alpha: 0.95)
        layer.name.frame = layer.tag.bounds.insetBy(dx: pad.width, dy: pad.height)
        layer.name.string = text
        layer.name.font = font
        layer.name.fontSize = font.pointSize
        layer.name.foregroundColor = SnapAccent.cgColor(accent.onHex)
        CATransaction.commit()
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

    // MARK: - The panels

    private func made(on screen: CGRect) -> Shown {
        let panel = FootprintPanel()
        panel.setFrame(screen, display: false)
        let content = NSView(frame: NSRect(origin: .zero, size: screen.size))
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        panel.contentView = content
        panel.orderFrontRegardless()
        return Shown(panel: panel, boxes: [])
    }

    private func madeBox(in panel: FootprintPanel) -> BoxLayers {
        let (box, hairline, rim) = SnapFootprint.layers()
        let scale = NSScreen.screens.first { $0.frame == panel.frame }?.backingScaleFactor ?? 2
        let tag = CALayer()
        tag.cornerRadius = 6
        tag.cornerCurve = .continuous
        let name = CATextLayer()
        name.contentsScale = scale
        name.truncationMode = .end
        tag.addSublayer(name)
        box.addSublayer(tag)
        panel.contentView?.layer?.addSublayer(box)
        return BoxLayers(box: box, hairline: hairline, rim: rim, tag: tag, name: name)
    }

    private func letGo(_ entry: Shown) {
        entry.panel.orderOut(nil)
        entry.panel.contentView = nil
    }
}
