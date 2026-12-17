import SwiftUI
import CoreGraphics
import LunaDesign

// MARK: - Colour

// MARK: - What a painter is given each frame

/// The body outline, already morphed towards the mailbox, and its resting
/// half-extents.
struct BuddyGeometry {
    let points: [CGPoint]
    let rx: CGFloat
    let ry: CGFloat
    let path: Path

    init(points: [CGPoint], rx: CGFloat, ry: CGFloat) {
        self.points = points; self.rx = rx; self.ry = ry
        var p = Path()
        if let first = points.first {
            p.move(to: first)
            for q in points.dropFirst() { p.addLine(to: q) }
            p.closeSubpath()
        }
        path = p
    }
}

/// A wave in progress: seconds since it started, and its strength (0 at the
/// ends, 1 in the middle).
public struct Wave: Equatable { let w: CGFloat; let k: CGFloat }

/// The emote playing now, how far through it is (0…1), and for how long (s).
struct EmoteProgress: Equatable { let emote: BotEmote; let p: CGFloat; let age: CGFloat }

/// Where the eyes go and what they are made of.
struct Face {
    var cy: CGFloat
    var tx: CGFloat
    var ty: CGFloat
    var ink: Color
    /// LED eyes (Chip, Pixel) throw a little light around themselves.
    var led: RGB? = nil
    var glow: CGFloat = 0
    /// Squared-off phosphor eyes (Pixel).
    var square = false
}

/// A little state a painter keeps between frames: an ear easing flat, a
/// flower opening, the angle Sol's rays have turned through.
public final class BuddyMemory {
    private var values: [String: CGFloat] = [:]
    public var flags: [String: String] = [:]

    /// Whether a value read in the current frame was still on its way to its
    /// target. Eased values only move when they are drawn, so the picture is
    /// not done changing until this is false — the engine keeps drawing until then.
    public private(set) var isSettling = false

    /// The frame being drawn, on the engine's clock, and the frame each eased
    /// value last moved in.
    private var frame: Double?
    private var movedAt: [String: Double] = [:]
    private var targets: [String: CGFloat] = [:]

    /// Marks the frame a draw belongs to, which `isSettling` then describes.
    /// A frame can be asked for more than once — the ring's host reads the
    /// outline, then the canvas draws — and the second time changes nothing.
    func beginDraw(at time: Double) {
        guard time != frame else { return }
        frame = time
        isSettling = false
    }

    /// Moves `key` towards `target`, starting at the target and landing on it
    /// once the gap is too small to see. `rate` is the share of the gap closed
    /// in a sixtieth of a second: a painter's ear folds as fast at 120 frames
    /// a second, or on a slow beat, as at 60. With no frame marked it is the
    /// share closed per call.
    func eased(_ key: String, _ target: CGFloat, rate: CGFloat = 0.14) -> CGFloat {
        guard var v = values[key] else {
            values[key] = target
            movedAt[key] = frame
            targets[key] = target
            return target
        }
        if let frame, let last = movedAt[key] {
            if frame != last {
                // One ordinary step out of a rest, or on the frame a target
                // changes: the time since the last frame was not spent
                // moving, and on a slow beat it is six steps' worth — a leap
                // before anything had been seen to move.
                let dt = frame - last
                let onItsWay = targets[key] == target
                let steps = onItsWay && dt > 0 && dt <= 0.11 ? CGFloat(dt * 60) : 1
                v += (target - v) * (1 - pow(1 - rate, steps))
            }
        } else {
            v += (target - v) * rate
        }
        if abs(target - v) < BotEngine.settledGap { v = target } else { isSettling = true }
        values[key] = v
        movedAt[key] = frame
        targets[key] = target
        return v
    }

    subscript(_ key: String) -> CGFloat? {
        get { values[key] }
        set { values[key] = newValue }
    }

    func reset() { values = [:]; flags = [:]; movedAt = [:]; targets = [:] }
}

/// A buddy's colours by key: its defaults with the user's overrides on top.
public struct Palette: Sendable {
    let defaults: [String: String]
    let overrides: [String: String]
    subscript(_ key: String) -> RGB { RGB(hex: overrides[key] ?? defaults[key] ?? "#808080") }
    public func hex(_ key: String) -> String { overrides[key] ?? defaults[key] ?? "#808080" }
}

/// Everything a painter needs to draw one frame — the study's `o`.
struct BuddyFrame {
    let R: CGFloat
    public let morph: CGFloat
    /// Seconds on the engine's clock.
    let time: CGFloat
    let geometry: BuddyGeometry
    public let pose: BotPose
    let state: BotState
    let stateConfig: BotStateCfg
    /// The state colour, animated towards the current state's.
    let stateColor: RGB
    /// A task's own colour (an integration's brand), which replaces the body colour.
    let taskColor: RGB?
    public let wave: Wave?
    public let emote: EmoteProgress?
    public let cue: StateCue
    public let tintBody: Bool
    public let palette: Palette
    public let memory: BuddyMemory
    /// Replaceable on a copy, for an emote that changes the eyes (a reboot, a blue screen).
    var drawEyes: (GraphicsContext, Face) -> Void

    var yaw: CGFloat { pose.yaw }
    var pitch: CGFloat { pose.pitch }
    var blush: CGFloat { pose.blush }
    var tint: CGFloat { pose.tint }
    var rx: CGFloat { geometry.rx }
    var ry: CGFloat { geometry.ry }
    var path: Path { geometry.path }

    /// The running emote if it is one of `emotes`.
    func playing(_ emotes: BotEmote...) -> EmoteProgress? {
        guard let e = emote, emotes.contains(e.emote) else { return nil }
        return e
    }
}

// MARK: - Shared painting

/// The study's shared painting helpers. Every glow is a gradient, never a blur.
public enum BuddyKit: Sendable {

    public static func smooth(_ a: CGFloat, _ b: CGFloat, _ v: CGFloat) -> CGFloat {
        let k = min(1, max(0, (v - a) / (b - a)))
        return k * k * (3 - 2 * k)
    }
    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// The furthest a drifting part may travel between two frames, in points.
    /// Under half a pixel on a Retina display the eye reads steps as motion.
    static let restStep: CGFloat = 0.2

    /// Frames a second that keep a part moving at `speed` (radii a second)
    /// under `restStep` a frame, for a buddy of radius `R`.
    static func restRate(speed: CGFloat, R: CGFloat) -> Double { Double(speed * R / restStep) }
    public static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo, min(hi, v)) }

    /// 0 → 1 → 0 over an emote's progress: up by `a`, down from `b`.
    static func env(_ p: CGFloat, _ a: CGFloat = 0.15, _ b: CGFloat = 0.8) -> CGFloat {
        smooth(0, a, p) * (1 - smooth(b, 1, p))
    }

    /// Attachments shrink into the mailbox and are dropped when too small to read.
    static func hardware(R: CGFloat, morph: CGFloat) -> CGFloat { (1 - morph) * smooth(7, 9.5, R) }

    /// The wag a waving attachment makes: 0 at rest, oscillating while the wave runs.
    static func wag(_ wave: Wave?, _ amp: CGFloat) -> CGFloat { wave.map { sin(13 * $0.w) * amp * $0.k } ?? 0 }
    static func lift(_ wave: Wave?) -> CGFloat { wave?.k ?? 0 }

    // MARK: Paths

    public static func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: max(0, min(r, w / 2, h / 2)))
    }
    public static func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
    }
    public static func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path { ellipse(cx, cy, r, r) }
    public static func polygon(_ pts: [CGPoint]) -> Path {
        var p = Path()
        guard let f = pts.first else { return p }
        p.move(to: f); for q in pts.dropFirst() { p.addLine(to: q) }; p.closeSubpath()
        return p
    }
    public static func star(_ ro: CGFloat, _ ri: CGFloat) -> Path {
        polygon((0..<10).map { i in
            let r = i.isMultiple(of: 2) ? ro : ri, a = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            return CGPoint(x: cos(a) * r, y: sin(a) * r)
        })
    }
    static func heart(_ s: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: s * 0.38))
        p.addCurve(to: CGPoint(x: 0, y: -s * 0.38), control1: CGPoint(x: -s * 1.05, y: -s * 0.15), control2: CGPoint(x: -s * 0.5, y: -s * 0.95))
        p.addCurve(to: CGPoint(x: 0, y: s * 0.38), control1: CGPoint(x: s * 0.5, y: -s * 0.95), control2: CGPoint(x: s * 1.05, y: -s * 0.15))
        p.closeSubpath()
        return p
    }

    /// A filled triangle whose corners are rounded by stroking it in its own colour.
    static func triangle(_ ctx: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, round: CGFloat, fill: Color) {
        let p = polygon([a, b, c])
        ctx.fill(p, with: .color(fill))
        if round > 0 { ctx.stroke(p, with: .color(fill), style: StrokeStyle(lineWidth: round, lineJoin: .round)) }
    }
    static func trianglePath(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, round: CGFloat) -> Path {
        let p = polygon([a, b, c])
        return round > 0 ? p.union(p.strokedPath(StrokeStyle(lineWidth: round, lineJoin: .round))) : p
    }

    public static func linear(_ stops: [(CGFloat, Color)], _ from: CGPoint, _ to: CGPoint) -> GraphicsContext.Shading {
        .linearGradient(Gradient(stops: stops.map { .init(color: $0.1, location: $0.0) }), startPoint: from, endPoint: to)
    }
    public static func radial(_ stops: [(CGFloat, Color)], _ center: CGPoint, _ r0: CGFloat, _ r1: CGFloat) -> GraphicsContext.Shading {
        .radialGradient(Gradient(stops: stops.map { .init(color: $0.1, location: $0.0) }), center: center, startRadius: r0, endRadius: r1)
    }

    // MARK: Body

    /// The colour pair for anything attached to the body: ears, rays, arms, trim.
    static func trim(_ f: BuddyFrame, _ top: RGB, _ bottom: RGB) -> (RGB, RGB) {
        if let bc = f.taskColor { return (bc.mix(.black, 0.08), bc.mix(.black, 0.30)) }
        return (top, bottom)
    }

    /// The study's corona — drawn only for the Glow cue, and never on a task colour.
    static func corona(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        guard f.cue == .glow, f.taskColor == nil else { return }
        let k = max(f.tint, 0.25), go = f.stateConfig.glowOpacity
        let glow = RGB(f.stateConfig.glow)
        let ga: CGFloat = f.state == .idle ? 0.35 : 1
        let a = (0.45 * k + 0.12) * go * ga, reach = 1.55 + go * 0.5
        let r = max(f.rx, f.ry) * reach
        ctx.fill(ellipse(0, 0, f.rx * reach, f.ry * reach),
                 with: radial([(0, glow.color(a)), (0.52, glow.color(a)), (1, glow.color(0))], .zero, 0, r))
    }

    /// The fill every buddy shares: the task colour when there is one,
    /// otherwise the buddy's gradient, the state wash (when asked for),
    /// the shadow rim and the highlight.
    static func fillBody(_ ctx: GraphicsContext, _ f: BuddyFrame, _ top: RGB, _ bottom: RGB, gain: CGFloat) {
        let rx = f.rx, ry = f.ry, path = f.path, R = f.R
        if let bc = f.taskColor {
            ctx.fill(path, with: linear([(0, bc.mix(.white, 0.38).color()), (1, bc.mix(.black, 0.14).color())],
                                        CGPoint(x: rx * 0.6, y: -ry * 0.8), CGPoint(x: -rx * 0.7, y: ry * 0.85)))
            return
        }
        ctx.fill(path, with: linear([(0, top.color()), (1, bottom.color())],
                                    CGPoint(x: rx * 0.7, y: -ry * 0.85), CGPoint(x: -rx * 0.8, y: ry * 0.9)))
        let wash = f.tintBody ? f.tint * (1 - f.morph) * gain : 0
        if wash > 0.01 {
            ctx.fill(path, with: linear([(0, f.stateColor.color(0.92 * wash)), (1, f.stateColor.color(0))],
                                        CGPoint(x: 0, y: ry), CGPoint(x: 0, y: -ry * 0.5)))
        }
        ctx.fill(path, with: radial([(0, .clear), (0.6, .clear), (1, Color.black.opacity(0.2))], .zero, R * 0.15, R * 1.25))
        ctx.fill(path, with: radial([(0, Color.white.opacity(0.5)), (1, Color.white.opacity(0))],
                                    CGPoint(x: rx * 0.34, y: -ry * 0.46), 0, R * 0.42))
    }

    /// Cheek blush, clipped to the body and travelling with the gaze.
    static func cheeks(_ ctx: GraphicsContext, _ f: BuddyFrame, cy: CGFloat, floor: CGFloat, spread: CGFloat = 0.55) {
        let bl = max(f.blush, floor, floor > 0 ? f.tint * 0.5 : 0) * (1 - f.morph)
        guard bl > 0.01 else { return }
        var c = ctx
        c.clip(to: f.path)
        let yo = sin(f.yaw) * f.rx * 0.8
        for sd: CGFloat in [-1, 1] {
            c.fill(ellipse(sd * f.rx * spread + yo, cy, f.R * 0.17, f.R * 0.1), with: .color(Color(.sRGB, red: 1, green: 120.0 / 255, blue: 150.0 / 255, opacity: 0.5 * bl)))
        }
    }

    /// Eyes clipped to the body, for every buddy whose face is the body itself.
    static func bodyEyes(_ ctx: GraphicsContext, _ f: BuddyFrame, _ face: Face) {
        var c = ctx
        c.clip(to: f.path)
        f.drawEyes(c, face)
    }

    /// A screen rect that settles lower and flatter as the head becomes the mailbox.
    struct ScreenRect { let x, y, w, h, r, cy, hw, hh: CGFloat }
    static func screenRect(R: CGFloat, morph m: CGFloat, vw: CGFloat, vh: CGFloat, vy: CGFloat, vr: CGFloat,
                           mvw: CGFloat, mvh: CGFloat, mvy: CGFloat) -> ScreenRect {
        let w = R * lerp(vw, mvw, m), h = R * lerp(vh, mvh, m), y = R * lerp(vy, mvy, m)
        return ScreenRect(x: -w, y: y - h, w: w * 2, h: h * 2, r: min(R * vr, w, h), cy: y, hw: w, hh: h)
    }

    struct ScreenStyle {
        var top: Color, bottom: Color
        var glow: CGFloat
        var glowColor: RGB? = nil
        var eyeGlow: CGFloat
        var travelX: CGFloat, travelY: CGFloat
        var scan: CGFloat = 0
        var square = false
    }

    /// A dark screen carrying LED eyes — Chip's visor, Pixel's CRT: panel,
    /// state glow, glass sheen, blush bars, the eyes, an overlay, scanlines.
    static func drawScreen(_ ctx: GraphicsContext, _ f: BuddyFrame, _ v: ScreenRect, led: RGB, style s: ScreenStyle,
                           over: ((GraphicsContext, ScreenRect) -> Void)? = nil) {
        let R = f.R
        var body = ctx
        body.clip(to: f.path)
        let panel = roundedRect(v.x, v.y, v.w, v.h, v.r)
        body.fill(panel, with: linear([(0, s.top), (1, s.bottom)], CGPoint(x: 0, y: v.y), CGPoint(x: 0, y: v.y + v.h)))
        var glass = body
        glass.clip(to: panel)
        let gk = max(f.tint, 0.2) * s.glow
        if gk > 0.005 {
            let c = s.glowColor ?? f.stateColor
            glass.fill(Path(CGRect(x: v.x, y: v.y, width: v.w, height: v.h)),
                       with: radial([(0, c.color(gk)), (1, c.color(0))], CGPoint(x: 0, y: v.y + v.h * 1.1), 0, v.w * 0.75))
        }
        glass.fill(Path(CGRect(x: v.x, y: v.y, width: v.w, height: v.h)),
                   with: linear([(0, Color.white.opacity(0.10)), (0.5, Color.white.opacity(0))], CGPoint(x: v.x, y: v.y), CGPoint(x: v.x + v.w * 0.6, y: v.y + v.h)))
        let bl = f.blush * (1 - f.morph)
        if bl > 0.01 {
            let yo = sin(f.yaw) * v.hw * 0.25
            for sd: CGFloat in [-1, 1] {
                glass.fill(roundedRect(sd * v.hw * 0.66 - R * 0.09 + yo, v.cy + v.hh * 0.52, R * 0.18, R * 0.06, R * 0.03),
                           with: .color(Color(.sRGB, red: 1, green: 120.0 / 255, blue: 150.0 / 255, opacity: 0.85 * bl)))
            }
        }
        f.drawEyes(glass, Face(cy: v.cy, tx: R * s.travelX, ty: R * s.travelY, ink: led.color(), led: led, glow: s.eyeGlow, square: s.square))
        over?(glass, v)
        if s.scan > 0 && R > 9 {
            let step = max(2, R * s.scan)
            var y = v.y
            var lines = Path()
            while y < v.y + v.h { lines.addRect(CGRect(x: v.x, y: y, width: v.w, height: step * 0.45)); y += step }
            glass.fill(lines, with: .color(Color.black.opacity(0.22)))
        }
        body.stroke(panel, with: .color(Color.black.opacity(0.35)), lineWidth: max(0.75, R * 0.025))
    }

    // MARK: Mouths (Sol and Kai)

    enum Mouth { case smile, laugh, o, yawn, frown, flat }

    /// Which mouth fits the running emote and the state.
    static func mouth(_ f: BuddyFrame) -> Mouth {
        if f.playing(.laugh, .dance) != nil { return .laugh }
        if f.playing(.yawn) != nil { return .yawn }
        if f.playing(.surprised, .boo) != nil { return .o }
        if f.playing(.sad) != nil || f.state == .error { return .frown }
        if f.playing(.annoyed) != nil || [.error, .ratelimit, .sleeping, .dizzy].contains(f.state) { return .flat }
        return .smile
    }

    static func drawMouth(_ ctx: GraphicsContext, x mx: CGFloat, y my: CGFloat, w: CGFloat, R: CGFloat, _ kind: Mouth, ink: Color, p: CGFloat) {
        let lw = max(0.7, R * 0.035)
        switch kind {
        case .laugh:
            var path = Path()
            path.move(to: CGPoint(x: mx - w, y: my - R * 0.02))
            path.addQuadCurve(to: CGPoint(x: mx + w, y: my - R * 0.02), control: CGPoint(x: mx, y: my + R * 0.26))
            path.closeSubpath()
            ctx.fill(path, with: .color(ink))
        case .o, .yawn:
            let k: CGFloat = kind == .yawn ? 0.6 + 0.4 * env(p, 0.3, 0.6) : 1
            ctx.fill(ellipse(mx, my + R * 0.04, w * 0.45 * k, R * 0.09 * k * (kind == .yawn ? 1.5 : 1)), with: .color(ink))
        case .smile, .frown, .flat:
            let bend: CGFloat = kind == .smile ? R * 0.09 : kind == .frown ? -R * 0.07 : 0
            var path = Path()
            path.move(to: CGPoint(x: mx - w, y: my))
            path.addQuadCurve(to: CGPoint(x: mx + w, y: my), control: CGPoint(x: mx, y: my + bend * 2))
            ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        }
    }

    // MARK: Eyes

    /// The soft light an LED eye throws on a screen. A gradient, not a blur.
    static func ledGlow(_ ctx: GraphicsContext, w: CGFloat, h: CGFloat, led: RGB, alpha a: CGFloat) {
        guard a > 0 else { return }
        let r = max(w, h) * 1.5
        ctx.fill(circle(0, 0, r), with: radial([(0, led.color(a)), (1, led.color(0))], .zero, 0, r))
    }

    /// One eye, centred on the origin. The engine's shapes, plus squared-off
    /// variants for phosphor eyes.
    static func eye(_ ctx: GraphicsContext, _ shape: EyeShape, w: CGFloat, h: CGFloat, open: CGFloat, sd: CGFloat,
                    ink: Color, time t: CGFloat, square sq: Bool) {
        var c = ctx
        func cr(_ r: CGFloat) -> CGFloat { sq ? min(r, w * 0.08) : r }
        let cap: CGLineCap = sq ? .butt : .round
        switch shape {
        case .wide, .pill:
            let ww = shape == .wide ? w * 1.16 : w, hh0 = shape == .wide ? h * 1.12 : h
            let hh = max(hh0 * open, ww * 0.3)
            c.fill(roundedRect(-ww / 2, -hh / 2, ww, hh, cr(min(ww / 2, hh / 2))), with: .color(ink))
        case .dot:
            c.fill(sq ? Path(CGRect(x: -w * 0.4, y: -w * 0.4, width: w * 0.8, height: w * 0.8)) : circle(0, 0, w * 0.45), with: .color(ink))
        case .line:
            c.rotate(by: .radians(-sd * 0.2))
            c.fill(roundedRect(-w * 0.78, -w * 0.21, w * 1.56, w * 0.42, cr(w * 0.21)), with: .color(ink))
        case .flat:
            c.fill(roundedRect(-w * 0.72, -w * 0.2, w * 1.44, w * 0.4, cr(w * 0.2)), with: .color(ink))
        case .happy:
            var p = Path()
            p.addArc(center: CGPoint(x: 0, y: h * 0.18), radius: w * 0.82, startAngle: .radians(.pi * 1.12), endAngle: .radians(.pi * 1.88), clockwise: false)
            c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: w * 0.5, lineCap: cap))
        case .closed:
            var p = Path()
            p.addArc(center: CGPoint(x: 0, y: -h * 0.08), radius: w * 0.78, startAngle: .radians(.pi * 0.15), endAngle: .radians(.pi * 0.85), clockwise: false)
            c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: w * 0.36, lineCap: cap))
        case .content:
            var p = Path()
            p.addArc(center: CGPoint(x: 0, y: -h * 0.12), radius: w * 0.85, startAngle: .radians(.pi * 0.15), endAngle: .radians(.pi * 0.85), clockwise: false)
            c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: w * 0.5, lineCap: cap))
        case .spiral:
            // Two and a fifth turns of an Archimedean spiral, spinning the
            // opposite way in each eye.
            let turns = stride(from: CGFloat(0), to: 4.4 * .pi, by: 0.2).map { angle in
                let radius = w * (0.06 + 0.058 * angle), spun = angle + t * 9 * sd
                return CGPoint(x: radius * cos(spun), y: radius * sin(spun))
            }
            c.stroke(Path { $0.addLines(turns) }, with: .color(ink), style: StrokeStyle(lineWidth: w * 0.22, lineCap: cap))
        case .heart:
            c.fill(heart(w * 1.2), with: .color(Color(hex: "#FF4D6D")))
        case .star:
            c.rotate(by: .radians(t * 1.5 * sd))
            c.fill(star(w * 1.05, w * 0.46), with: .color(Color(hex: "#F7B32B")))
        case .tired:
            c.fill(roundedRect(-w / 2, -h * 0.02, w, h * 0.38, cr(w / 2)), with: .color(ink))
            c.fill(roundedRect(-w * 0.62, -h * 0.1, w * 1.24, w * 0.22, cr(w * 0.11)), with: .color(ink))
        case .wink:
            if sd < 0 {
                c.fill(roundedRect(-w / 2, -h / 2, w, h, cr(w / 2)), with: .color(ink))
            } else {
                var p = Path()
                p.addArc(center: CGPoint(x: 0, y: h * 0.18), radius: w * 0.82, startAngle: .radians(.pi * 1.12), endAngle: .radians(.pi * 1.88), clockwise: false)
                c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: w * 0.5, lineCap: cap))
            }
        case .cup:
            // Flat on top, round underneath: the eye looking up at a file it
            // is about to take.
            let top = -h * 0.275, bowl = h * 0.275 - w / 2
            c.fill(Path { cup in
                cup.addLines([CGPoint(x: -w / 2, y: bowl), CGPoint(x: -w / 2, y: top), CGPoint(x: w / 2, y: top)])
                cup.addArc(center: CGPoint(x: 0, y: bowl), radius: w / 2, startAngle: .zero, endAngle: .radians(.pi), clockwise: false)
            }, with: .color(ink))
        }
    }
}

extension BuddyShape {
    /// The mailbox morph for any outline sampled by angle: each vertex travels
    /// to where the ray at its sample angle leaves the mailbox rect. This is how
    /// every buddy — not only the disc — turns into the mailbox.
    public static func morph(_ points: [CGPoint], morph m: CGFloat, R: CGFloat) -> [CGPoint] {
        guard m > 0, points.count > 1 else { return points }
        let n = CGFloat(points.count - 1)
        return points.enumerated().map { i, p in
            let a = CGFloat(i) / n * .pi * 2
            let q = rayRoundedRect(ca: cos(a), sa: sin(a), halfWidth: R * 1.0, halfHeight: R * 0.94, cornerRadius: R * 0.42)
            return CGPoint(x: p.x + (q.x - p.x) * m, y: p.y + (q.y - p.y) * m)
        }
    }
}
