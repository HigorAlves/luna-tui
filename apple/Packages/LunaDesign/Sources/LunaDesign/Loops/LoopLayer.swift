import SwiftUI
import LunaDesign
import AppKit
import QuartzCore

/// A loop Core Animation runs — in the window server, at no cost to the app.
///
/// A SwiftUI `repeatForever` animation is worked out in-process on every
/// display refresh and redraws whatever sits beside it: the spinner in the
/// closed island's ear cost 12 % of a core for as long as a session worked,
/// with the buddy drawing nothing at all. Handed to Core Animation the same
/// loop costs the app nothing, and runs at the display's own rate.
///
/// `ImageRenderer` cannot draw an AppKit view, so a caller shows its own still
/// picture until `live` says this one is in a window (see `GlyphSpinner`).
///
/// With Reduce Motion on the loop holds still: the layers are drawn at rest
/// and given no animation (docs/design/island/island-redesign.html stops its
/// spinner and its pulse under `prefers-reduced-motion`).
public struct LoopLayer: NSViewRepresentable {
    public enum Loop: Equatable, Sendable {
        /// A quarter arc turning once every 0.9 s on a faint track.
        case spin(NSColor)
        /// A ring growing from 0.9 to 1.6 as it fades, every 1.6 s, easing out.
        case pulse(NSColor)
        /// Three dots swelling one after the other, for a reply on its way.
        case dots(NSColor)
        /// The drop zone's dashed border, its dashes moving 20 points a second
        /// around the rounded rectangle. Resting, it breathes between 11 % and
        /// 15 % opacity; under a dragged file it holds at 65 %.
        case march(NSColor, breathes: Bool)
        /// A board card's border: a thin band at the card's corner radius,
        /// a conic gradient from one colour to the other turning once every
        /// 3 s. Only the band is painted; the card's fill is untouched.
        case orbit(NSColor, NSColor, corner: CGFloat, width: CGFloat)
    }

    public let loop: Loop
    @Binding public var live: Bool

    public init(loop: Loop, live: Binding<Bool>) {
        self.loop = loop
        self._live = live
    }

    public func makeNSView(context: Context) -> LoopLayerView {
        let view = LoopLayerView()
        view.holdsStill = context.environment.accessibilityReduceMotion
        view.loop = loop
        // Told from inside AppKit's view update, so the state changes after it.
        view.onWindow = { inWindow in DispatchQueue.main.async { live = inWindow } }
        return view
    }

    public func updateNSView(_ view: LoopLayerView, context: Context) {
        view.holdsStill = context.environment.accessibilityReduceMotion
        view.loop = loop
    }
}

public final class LoopLayerView: NSView {
    public var loop: LoopLayer.Loop? { didSet { if loop != oldValue { rebuild() } } }
    /// Reduce Motion: the loop is drawn at rest and does not run.
    public var holdsStill = false { didSet { if holdsStill != oldValue { rebuild() } } }
    public var onWindow: ((Bool) -> Void)?

    /// Flipped like SwiftUI, so the arc starts at three o'clock and turns
    /// clockwise, as the shape it replaces did.
    public override var isFlipped: Bool { true }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override func layout() {
        super.layout()
        rebuild()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window != nil)
        rebuild()   // an animation does not survive its layer leaving the window
    }

    /// The layers a loop moves, for `bounds`. Exposed for tests.
    public private(set) var movers: [CAShapeLayer] = []
    public var moving: CAShapeLayer? { movers.first }
    /// The orbit's pattern, turning. Nil for the other loops.
    public private(set) var orbiting: CAGradientLayer?

    /// The typing dots: three of this size, this far apart, inset like this.
    /// The SwiftUI picture `TypingDotsView` shows for a snapshot is laid out
    /// from the same numbers.
    public static let dotSize: CGFloat = 5
    public static let dotSpacing: CGFloat = 4
    public static let dotInset = CGSize(width: 2, height: 4)
    /// A dot at rest, and at the top of its swell.
    public static let dotScale: (rest: CGFloat, swell: CGFloat) = (0.6, 1.2)

    private func rebuild() {
        guard let layer else { return }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        movers = []
        orbiting = nil
        guard let loop, bounds.width > 0, bounds.height > 0 else { return }
        let circle = CGPath(ellipseIn: bounds, transform: nil)

        func shape(_ path: CGPath, _ color: CGColor, width: CGFloat) -> CAShapeLayer {
            let s = CAShapeLayer()
            s.frame = bounds
            s.path = path
            s.fillColor = nil
            s.strokeColor = color
            s.lineWidth = width
            return s
        }

        switch loop {
        case .spin(let color):
            layer.addSublayer(shape(circle, NSColor.white.withAlphaComponent(0.12).cgColor, width: 2))
            let quarter = CGMutablePath()
            quarter.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: bounds.width / 2,
                           startAngle: 0, endAngle: .pi / 2, clockwise: false)
            let arc = shape(quarter, color.cgColor, width: 2)
            arc.lineCap = .round
            layer.addSublayer(arc)
            movers = [arc]
            guard !holdsStill else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = 2 * Double.pi
            spin.duration = Motion.Loop.spin
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            arc.add(spin, forKey: Self.loopKey)

        case .pulse(let color):
            // At rest the ring is not there at all, as in the study, whose
            // ring is transparent until its animation runs.
            let ring = shape(circle, color.cgColor, width: 1.5)
            ring.opacity = 0
            layer.addSublayer(ring)
            movers = [ring]
            guard !holdsStill else { return }
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.9
            grow.toValue = 1.6
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.9
            fade.toValue = 0
            let pulse = CAAnimationGroup()
            pulse.animations = [grow, fade]
            pulse.duration = Motion.Loop.pulse
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pulse.repeatCount = .infinity
            pulse.isRemovedOnCompletion = false
            ring.add(pulse, forKey: Self.loopKey)

        case .dots(let color):
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            for i in 0..<3 {
                let dot = CAShapeLayer()
                dot.frame = CGRect(x: Self.dotInset.width + CGFloat(i) * (Self.dotSize + Self.dotSpacing),
                                   y: Self.dotInset.height, width: Self.dotSize, height: Self.dotSize)
                dot.path = CGPath(ellipseIn: dot.bounds, transform: nil)
                dot.fillColor = color.cgColor
                dot.transform = CATransform3DMakeScale(Self.dotScale.rest, Self.dotScale.rest, 1)
                layer.addSublayer(dot)
                movers.append(dot)
                guard !holdsStill else { continue }
                let swell = CABasicAnimation(keyPath: "transform.scale")
                swell.fromValue = Self.dotScale.rest
                swell.toValue = Self.dotScale.swell
                swell.duration = Motion.Loop.dot
                swell.autoreverses = true
                swell.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                swell.repeatCount = .infinity
                swell.isRemovedOnCompletion = false
                // Each starts a beat after the one before; until its turn it
                // waits at rest, where its layer already is.
                swell.beginTime = now + Double(i) * Motion.Loop.dotStagger
                dot.add(swell, forKey: Self.loopKey)
            }

        case .march(let color, let breathes):
            let border = shape(CGPath(roundedRect: bounds, cornerWidth: Self.marchCorner,
                                      cornerHeight: Self.marchCorner, transform: nil),
                               color.cgColor, width: 1.5)
            border.lineDashPattern = Self.marchDash
            border.opacity = breathes ? Self.marchOpacity.rest : Self.marchOpacity.over
            layer.addSublayer(border)
            movers = [border]
            guard !holdsStill else { return }
            // One whole dash pattern a lap, so the lap's end meets its start.
            let lap = CGFloat(Self.marchDash.reduce(0) { $0 + $1.doubleValue })
            let march = CABasicAnimation(keyPath: "lineDashPhase")
            march.fromValue = 0
            march.toValue = lap
            march.duration = lap / 20
            march.repeatCount = .infinity
            var parts = [march]
            if breathes {
                let breath = CABasicAnimation(keyPath: "opacity")
                breath.fromValue = Self.marchOpacity.breath.lowerBound
                breath.toValue = Self.marchOpacity.breath.upperBound
                breath.duration = .pi / 0.9   // a whole breath in 7 s
                breath.autoreverses = true
                breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                breath.repeatCount = .infinity
                parts.append(breath)
            }
            let both = CAAnimationGroup()
            both.animations = parts
            both.duration = .greatestFiniteMagnitude
            both.isRemovedOnCompletion = false
            border.add(both, forKey: Self.loopKey)

        case .orbit(let from, let to, let corner, let width):
            // The band: the card's outline with its inset rubbed out (even-odd).
            let ring = CAShapeLayer()
            ring.frame = bounds
            let path = CGMutablePath()
            path.addRoundedRect(in: bounds, cornerWidth: corner, cornerHeight: corner)
            let inset = bounds.insetBy(dx: width, dy: width)
            path.addRoundedRect(in: inset, cornerWidth: max(0, corner - width), cornerHeight: max(0, corner - width))
            ring.path = path
            ring.fillRule = .evenOdd
            ring.fillColor = NSColor.black.cgColor
            let holder = CALayer()
            holder.frame = bounds
            holder.mask = ring
            let pattern = CAGradientLayer()
            pattern.type = .conic
            pattern.startPoint = CGPoint(x: 0.5, y: 0.5)
            pattern.endPoint = CGPoint(x: 0.5, y: 0)
            pattern.colors = [from.cgColor, to.cgColor, from.withAlphaComponent(0.25).cgColor, from.cgColor]
            pattern.locations = [0, 0.28, 0.5, 1]
            // A square as wide as the diagonal covers the card at any angle.
            let reach = hypot(bounds.width, bounds.height)
            pattern.bounds = CGRect(x: 0, y: 0, width: reach, height: reach)
            pattern.position = CGPoint(x: bounds.midX, y: bounds.midY)
            holder.addSublayer(pattern)
            layer.addSublayer(holder)
            orbiting = pattern
            guard !holdsStill else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = 2 * Double.pi
            turn.duration = Motion.Loop.orbit
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            pattern.add(turn, forKey: Self.loopKey)
        }
    }

    public static let loopKey = "loop"

    /// The drop zone's border: its corner, its dashes, and its opacity under a
    /// file, at rest, and the two ends of its breath.
    public static let marchCorner: CGFloat = 20
    public static let marchDash: [NSNumber] = [6, 5]
    public static let marchOpacity: (over: Float, rest: Float, breath: ClosedRange<Float>) = (0.65, 0.13, 0.11...0.15)
}
