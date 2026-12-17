import SwiftUI
import LunaDesign
import AppKit
import QuartzCore
import BuddyEngine

/// Where a buddy's canvas hands its ring to Core Animation.
///
/// The canvas steps the engine, then gives this layer the ring the engine
/// left out of its picture (`RingLoop`): the band, drawn here as the canvas
/// would draw it, masks a conic pattern that Core Animation turns in the
/// window server. A session can work for hours and the app draws nothing.
struct RingLoopView: NSViewRepresentable {
    let host: RingLoopHost

    func makeNSView(context: Context) -> RingLoopLayerView {
        let view = RingLoopLayerView()
        host.view = view
        view.onResize = { [host] in host.onResize?() }
        return view
    }

    func updateNSView(_ view: RingLoopLayerView, context: Context) {
        host.view = view
    }
}

/// The canvas's handle on its ring layer: SwiftUI builds the view, the canvas
/// talks to it after each step, outside SwiftUI's own update.
@MainActor
final class RingLoopHost {
    weak var view: RingLoopLayerView?
    /// The canvas changed size (see `RingLoopLayerView.onResize`).
    var onResize: (() -> Void)?
    /// Whether a layer is on screen to turn the ring. Without one — a
    /// snapshot, a canvas not yet in a window — the canvas draws it itself.
    var isLive: Bool { view?.window != nil }
}

final class RingLoopLayerView: NSView {
    /// The pattern, turning. Nil while there is no loop to show.
    private(set) var turning: CAGradientLayer?
    private let holder = CALayer()
    private let band = CALayer()
    private let drawer = BandDrawer()
    private var shown: RingLoop?

    static let turnKey = "turn"

    /// Told when the view's size changes. SwiftUI resizes the canvas on every
    /// frame of the island's spring without stepping the engine, which may be
    /// at rest: this is how the canvas hears of it, and steps.
    var onResize: (() -> Void)?
    private var laidOutSize = CGSize.zero

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        onResize?()
    }

    /// The canvas's coordinates: y down, and a positive turn is clockwise.
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        band.delegate = drawer
        holder.delegate = drawer
        holder.mask = band
        holder.isHidden = true
        layer?.addSublayer(holder)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The buddy takes the clicks, through the window controller.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `loop` as the frame at `now` draws the buddy, the pattern at the
    /// angle the canvas would have it at: `since` is the engine's own zero.
    func show(_ loop: RingLoop?, at now: Double, since t0: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let loop, bounds.width > 0, bounds.height > 0 else {
            turning?.removeFromSuperlayer()
            turning = nil
            shown = nil
            holder.isHidden = true
            return
        }
        holder.isHidden = false
        holder.frame = bounds
        band.frame = bounds
        band.contentsScale = window?.backingScaleFactor ?? 2

        if turning == nil || shown?.kind != loop.kind || shown?.color != loop.color {
            turning?.removeFromSuperlayer()
            let pattern = Self.pattern(loop.kind, color: loop.color)
            pattern.delegate = drawer
            // Big enough to cover the canvas whichever way it is turned.
            let reach = hypot(bounds.width, bounds.height)
            pattern.bounds = CGRect(x: 0, y: 0, width: reach * 2, height: reach * 2)
            let period = 1 / StateCueRenderer.turnsPerSecond(loop.kind)
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = 2 * Double.pi
            turn.duration = period
            turn.timeOffset = max(0, now - t0).truncatingRemainder(dividingBy: period)
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            pattern.add(turn, forKey: Self.turnKey)
            holder.addSublayer(pattern)
            turning = pattern
        }
        // The pattern turns about the buddy's centre, which floats with it.
        turning?.position = loop.center

        if shown != loop {
            drawer.loop = loop
            band.setNeedsDisplay()
        }
        shown = loop
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // An animation does not survive its layer leaving the window; the
        // next step of the canvas builds it again.
        if window == nil { show(nil, at: 0, since: 0) }
    }

    /// The conic pattern for `kind`: its first stop at twelve o'clock, going
    /// clockwise, as the canvas's conic gradient does.
    static func pattern(_ kind: RingLoop.Kind, color: RGB) -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.type = .conic
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        let stops = StateCueRenderer.pattern(kind)
        layer.colors = stops.map { CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: $0.alpha) }
        layer.locations = stops.map { NSNumber(value: Double($0.location)) }
        return layer
    }

    /// The band, as `StateCueRenderer.fillBand` paints it: everything within
    /// gap + width of the outline, then the outline grown by the gap rubbed
    /// out. `ctx` has y down, like the canvas.
    nonisolated static func drawBand(_ loop: RingLoop, in ctx: CGContext) {
        let outline = loop.silhouette.cgPath
        ctx.saveGState()
        ctx.translateBy(x: loop.center.x, y: loop.center.y)
        if loop.tilt != 0 { ctx.rotate(by: loop.tilt) }
        ctx.scaleBy(x: loop.scale.width, y: loop.scale.height)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: loop.opacity))
        ctx.setLineWidth((loop.gap + loop.width) * 2)
        ctx.addPath(outline)
        ctx.strokePath()
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(loop.gap * 2)
        ctx.addPath(outline)
        ctx.strokePath()
        ctx.addPath(outline)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// Draws the mask, and keeps Core Animation from animating what the canvas
/// sets: the band moves with the buddy's frames, not on a fade of its own.
private final class BandDrawer: NSObject, CALayerDelegate {
    var loop: RingLoop?

    func draw(_ layer: CALayer, in ctx: CGContext) {
        guard let loop else { return }
        // A layer's context comes y up unless its geometry is flipped.
        if ctx.ctm.d > 0 {
            ctx.translateBy(x: 0, y: layer.bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        RingLoopLayerView.drawBand(loop, in: ctx)
    }

    func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
}
