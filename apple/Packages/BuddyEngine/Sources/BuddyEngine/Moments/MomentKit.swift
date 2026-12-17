import SwiftUI
import LunaDesign
import AppKit

// MARK: - A moment

/// Where a buddy is at one instant of a moment, and how it looks. Ported
/// from moments.js: centre, size, squash about an anchor below the centre
/// (its feet), a turn, a fade, an edge it hides behind.
public struct MomentPose: Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var s: CGFloat
    public var sx: CGFloat = 1
    public var sy: CGFloat = 1
    public var rot: CGFloat = 0
    public var alpha: CGFloat = 1
    /// The squash anchor, below the centre, as a share of the size.
    public var ay: CGFloat = 0
    /// Nothing below this height is drawn (an edge it rises from behind).
    public var clipBottom: CGFloat? = nil
    public var look = CGPoint.zero
    public var eye: EyeShape? = nil

    public init(x: CGFloat, y: CGFloat, s: CGFloat, sx: CGFloat = 1, sy: CGFloat = 1, rot: CGFloat = 0, alpha: CGFloat = 1,
                ay: CGFloat = 0, clipBottom: CGFloat? = nil, look: CGPoint = .zero, eye: EyeShape? = nil) {
        self.x = x; self.y = y; self.s = s; self.sx = sx; self.sy = sy; self.rot = rot; self.alpha = alpha
        self.ay = ay; self.clipBottom = clipBottom; self.look = look; self.eye = eye
    }
}

/// Something the engine does at a set time: an emote, a wave, a word.
struct MomentCue {
    public let t: CGFloat
    let run: @MainActor (BotEngine) -> Void
    init(_ t: CGFloat, _ run: @escaping @MainActor (BotEngine) -> Void) { self.t = t; self.run = run }
}

/// A buddy's greeting or file drop: its pose at time t, props drawn behind
/// and in front of it, things drawn with it in its own coordinates (Luna's
/// hands, Chip's visor), and cues for the engine.
public struct Moment: Sendable {
    public typealias Draw = @MainActor (GraphicsContext, CGFloat) -> Void
    public typealias DrawWith = @MainActor (GraphicsContext, CGFloat, MomentPose) -> Void

    var title: String
    var cues: [MomentCue] = []
    public var pose: @MainActor (CGFloat) -> MomentPose
    public var back: Draw? = nil
    public var front: DrawWith? = nil
    /// Drawn with the buddy, behind it, in its own coordinates (centre at 0, 0).
    var behind: DrawWith? = nil
    /// Drawn with the buddy, over it, in its own coordinates.
    var over: DrawWith? = nil
    /// A change to the shared approach while a file is dragged over (Miso crouches).
    public var approach: (@MainActor (inout MomentPose, CGFloat, Bool) -> Void)? = nil
    /// The beats, for the study's labels and for tests.
    var beats: [(CGFloat, String)] = []
}

// MARK: - Playing one

/// Plays a moment: fires its cues as time passes, keeps the engine's gaze
/// and eyes on the pose, and draws the buddy where the pose puts it.
@MainActor
public final class MomentPlayer {
    public let engine = BotEngine()
    public let buddy: BuddyID
    public private(set) var moment: Moment
    private var t: CGFloat = 0
    private var fired = 0
    private var cues: [MomentCue]

    public init(buddy: BuddyID, moment: Moment, look: BuddyLook) {
        self.buddy = buddy
        self.moment = moment
        cues = moment.cues.sorted { $0.t < $1.t }
        engine.buddy = buddy
        engine.cue = look.stateCue
        engine.tintBody = look.tintBody
        engine.paletteOverrides = look.palettes[buddy] ?? [:]
        engine.setState(.idle, force: true)
    }

    /// Moves to `time`, firing every cue passed on the way. Time only goes forward.
    public func advance(to time: CGFloat) {
        guard time > t else { return }
        let dt = min(0.05, time - t)
        t = time
        while fired < cues.count && cues[fired].t <= t { cues[fired].run(engine); fired += 1 }
        let p = moment.pose(t)
        engine.lookX = p.look.x
        engine.lookY = p.look.y
        if let e = p.eye { engine.eyeOverride = e; engine.eyeOverrideUntil = CACurrentMediaTime() + 0.12 }
        engine.update(dt: Double(dt))
    }

    var time: CGFloat { t }

    /// Starts the moment at `time`: cues before it are taken as done.
    public func start(at time: CGFloat) {
        t = time
        fired = cues.firstIndex { $0.t > time } ?? cues.count
    }

    private var lastIdle: CFTimeInterval = 0

    /// Runs the engine on a pose from outside the moment — the drag before a
    /// drop — without moving the moment's time.
    public func idle(_ p: MomentPose) {
        let now = CACurrentMediaTime(), dt = lastIdle == 0 ? 1.0 / 60 : min(0.05, now - lastIdle)
        lastIdle = now
        engine.lookX = p.look.x
        engine.lookY = p.look.y
        if let e = p.eye { engine.eyeOverride = e; engine.eyeOverrideUntil = now + 0.12 }
        engine.update(dt: dt)
    }

    /// The buddy, as `p` places it.
    public func draw(_ ctx: GraphicsContext, _ p: MomentPose) {
        guard p.alpha > 0.005, p.s >= 1 else { return }
        var c = ctx
        if let b = p.clipBottom { c.clip(to: Path(CGRect(x: -10_000, y: -10_000, width: 20_000, height: b + 10_000))) }
        c.opacity *= p.alpha
        let w = p.s / 0.6, ay = p.ay * p.s
        c.translateBy(x: p.x, y: p.y + ay)
        c.rotate(by: .radians(p.rot))
        c.scaleBy(x: p.sx, y: p.sy)
        c.translateBy(x: 0, y: -ay)
        moment.behind?(c, t, p)
        var b = c
        b.translateBy(x: -w / 2, y: -w / 2)
        engine.drawAll(context: b, size: CGSize(width: w, height: w), at: CACurrentMediaTime())
        moment.over?(c, t, p)
    }
}

// MARK: - Timing

public func mSeg(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { Ease.seg(t, a, b) }
public func mLerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
func mClamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo, min(hi, v)) }
/// The greeting's overshoot, for things that pop in.
public func mEb(_ t: CGFloat) -> CGFloat { Ease.backOvershoot(t, Ease.Overshoot.greeting) }
/// 0 → 1 → 0 over [a, b].
func mBump(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { t <= a || t >= b ? 0 : sin(.pi * mSeg(t, a, b)) }
/// A jump from y0 to y1 that peaks h above the straight line, over [a, b].
func mArc(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ h: CGFloat) -> CGFloat {
    let u = mSeg(t, a, b); return mLerp(y0, y1, u) - h * 4 * u * (1 - u)
}
/// Pops in with an overshoot from `a`, over `d`.
func mPop(_ t: CGFloat, _ a: CGFloat, _ d: CGFloat = 0.32) -> CGFloat { mEb(mSeg(t, a, a + d)) }
/// Keyframes: (time, value, ease arriving at it).
func mKf(_ t: CGFloat, _ keys: [(CGFloat, CGFloat, (CGFloat) -> CGFloat)]) -> CGFloat {
    guard let first = keys.first else { return 0 }
    if t <= first.0 { return first.1 }
    for i in 1..<keys.count where t <= keys[i].0 {
        return mLerp(keys[i - 1].1, keys[i].1, keys[i].2(mSeg(t, keys[i - 1].0, keys[i].0)))
    }
    return keys[keys.count - 1].1
}

/// A fixed table of random values, the same on every run, so props do not jitter between frames.
func mTable<T>(_ n: Int, seed: UInt32, _ make: (Int, () -> CGFloat) -> T) -> [T] {
    var s = seed &* 2654435761 | 1
    let r: () -> CGFloat = {
        s ^= s << 13; s ^= s >> 17; s ^= s << 5
        return CGFloat(s % 1_000_000) / 1_000_000
    }
    return (0..<n).map { make($0, r) }
}

// MARK: - Drawing helpers

private typealias K = BuddyKit

/// The file that was dropped, drawn wherever a moment puts it; its own icon when there is one.
@MainActor
public enum MomentFile: Sendable {
    public static var icon: NSImage?
}

/// The dragged file: its icon, or a page with a folded corner and a blue stripe.
@MainActor
public func mDoc(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ sc: CGFloat = 1, _ rot: CGFloat = 0, _ a: CGFloat = 1, tint: Color? = nil) {
    guard a > 0.005, sc > 0.01 else { return }
    let w: CGFloat = 34, h: CGFloat = 42, fold: CGFloat = 8
    var c = ctx
    c.translateBy(x: x, y: y); c.rotate(by: .radians(rot)); c.scaleBy(x: sc, y: sc); c.opacity *= a
    c.drawLayer { l in
        if let icon = MomentFile.icon {
            l.draw(Image(nsImage: icon), in: CGRect(x: -w / 2 - 4, y: -h / 2 - 2, width: w + 8, height: h + 4))
        } else {
            var page = Path()
            page.move(to: CGPoint(x: -w / 2 + 2, y: -h / 2)); page.addLine(to: CGPoint(x: w / 2 - fold, y: -h / 2)); page.addLine(to: CGPoint(x: w / 2, y: -h / 2 + fold))
            page.addLine(to: CGPoint(x: w / 2, y: h / 2 - 2)); page.addQuadCurve(to: CGPoint(x: w / 2 - 2, y: h / 2), control: CGPoint(x: w / 2, y: h / 2))
            page.addLine(to: CGPoint(x: -w / 2 + 2, y: h / 2)); page.addQuadCurve(to: CGPoint(x: -w / 2, y: h / 2 - 2), control: CGPoint(x: -w / 2, y: h / 2))
            page.addLine(to: CGPoint(x: -w / 2, y: -h / 2 + 2)); page.addQuadCurve(to: CGPoint(x: -w / 2 + 2, y: -h / 2), control: CGPoint(x: -w / 2, y: -h / 2))
            l.fill(page, with: .color(Color(hex: "#F4F4F6")))
            l.fill(K.polygon([CGPoint(x: w / 2 - fold, y: -h / 2), CGPoint(x: w / 2 - fold, y: -h / 2 + fold), CGPoint(x: w / 2, y: -h / 2 + fold)]), with: .color(Color.black.opacity(0.16)))
            l.fill(K.roundedRect(-w / 2 + w * 0.18, -h / 2 + h * 0.58, w * 0.64, h * 0.16, 2), with: .color(Color(hex: "#3B82F6")))
        }
        if let tint {
            l.blendMode = .sourceAtop
            l.fill(Path(CGRect(x: -w, y: -h, width: w * 2, height: h * 2)), with: .color(tint.opacity(0.55)))
        }
    }
}

func mGlow(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ col: RGB, _ a: CGFloat = 1) {
    guard a > 0.003, r > 0.1 else { return }
    ctx.fill(K.circle(x, y, r), with: K.radial([(0, col.color(a)), (1, col.color(0))], CGPoint(x: x, y: y), 0, r))
}

func mStar4(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ rot: CGFloat, _ col: Color, _ a: CGFloat) {
    guard a > 0.005 else { return }
    var c = ctx
    c.translateBy(x: x, y: y); c.rotate(by: .radians(rot)); c.opacity *= a
    c.fill(K.polygon((0..<8).map { i in let rr = i % 2 == 1 ? r * 0.28 : r, an = CGFloat(i) * .pi / 4; return CGPoint(x: cos(an) * rr, y: sin(an) * rr) }), with: .color(col))
}

func mText(_ ctx: GraphicsContext, _ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, weight: Font.Weight = .semibold, color: Color, anchor: UnitPoint = .leading, mono: Bool = false) {
    ctx.draw(Text(s).font(.system(size: size, weight: weight, design: mono ? .monospaced : .default)).foregroundColor(color), at: CGPoint(x: x, y: y), anchor: anchor)
}

/// A speech balloon above a point, typing its line in.
func mBalloon(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ s: String, _ k: CGFloat, typed: CGFloat = 1) {
    guard k > 0.01 else { return }
    let fs: CGFloat = 12.5, font = NSFont.systemFont(ofSize: fs, weight: .semibold)
    let w = (s as NSString).size(withAttributes: [.font: font]).width + 20, h: CGFloat = 26
    let shown = String(s.prefix(Int((CGFloat(s.count) * typed).rounded(.up))))
    var c = ctx
    c.translateBy(x: x, y: y); c.scaleBy(x: mEb(k), y: mEb(k)); c.opacity *= min(1, k * 1.5)
    c.fill(K.roundedRect(-10, -h, w, h, 13), with: .color(.white))
    c.fill(K.polygon([CGPoint(x: -2, y: -2), CGPoint(x: -8, y: 7), CGPoint(x: 8, y: -2)]), with: .color(.white))
    mText(c, shown, 0, -h / 2, size: fs, color: Color(hex: "#16181E"))
}

/// A burst of four-point sparkles from a point.
func mSparkles(_ ctx: GraphicsContext, _ t: CGFloat, _ t0: CGFloat, _ x: CGFloat, _ y: CGFloat, _ n: Int, _ r: CGFloat,
               _ col: Color = Color(hex: "#FFF4C2"), _ d: CGFloat = 0.8, seed: UInt32 = 3) {
    guard t >= t0, t <= t0 + d else { return }
    let k = mSeg(t, t0, t0 + d)
    for s in mTable(n, seed: seed, { i, r in (a: CGFloat(i) / CGFloat(n) * .pi * 2 + r() * 0.5, v: 0.6 + r() * 0.6, s: 0.6 + r() * 0.7) }) {
        mStar4(ctx, x + cos(s.a) * r * s.v * Ease.out(k), y + sin(s.a) * r * s.v * Ease.out(k), 5 * s.s * (1 - k * 0.6), k * 2, col, 1 - k)
    }
}

/// Puffs kicked up sideways where something lands.
func mDust(_ ctx: GraphicsContext, _ t: CGFloat, _ t0: CGFloat, _ x: CGFloat, _ y: CGFloat, n: Int = 4, seed: UInt32 = 5) {
    guard t >= t0, t <= t0 + 0.6 else { return }
    let k = mSeg(t, t0, t0 + 0.6)
    for d in mTable(n, seed: seed, { i, r in (dir: CGFloat(i % 2 == 1 ? 1 : -1), v: 0.6 + r() * 0.6, s: 3 + r() * 3) }) {
        ctx.fill(K.circle(x + d.dir * Ease.out(k) * 22 * d.v, y - 2 - k * 6, d.s * (1 + k)), with: .color(Color(.sRGB, red: 220 / 255, green: 224 / 255, blue: 232 / 255, opacity: 0.5 * (1 - k))))
    }
}

/// Rising sparks or embers, between t0 and t1.
func mEmbers(_ ctx: GraphicsContext, _ t: CGFloat, _ t0: CGFloat, _ t1: CGFloat, _ x: CGFloat, _ y: CGFloat, spread: CGFloat, n: Int, _ col: RGB, seed: UInt32 = 21) {
    guard t >= t0, t <= t1 + 1 else { return }
    for e in mTable(n, seed: seed, { _, r in (d: r() * (t1 - t0), dx: (r() - 0.5) * spread, v: 28 + r() * 40, s: 1 + r() * 1.8, w: r() * 6) }) {
        let age = t - t0 - e.d
        guard age >= 0, age <= 1, t0 + e.d <= t1 else { continue }
        mGlow(ctx, x + e.dx + sin(age * 5 + e.w) * 4, y - age * e.v, e.s * 3, col, (1 - age) * 0.9)
    }
}

func mCheck(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ col: Color, width: CGFloat = 2.4) {
    var p = Path()
    p.move(to: CGPoint(x: x - s * 0.5, y: y)); p.addLine(to: CGPoint(x: x - s * 0.12, y: y + s * 0.38)); p.addLine(to: CGPoint(x: x + s * 0.55, y: y - s * 0.4))
    ctx.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
}

/// The engine's speech tag, from beside the buddy.
@MainActor
func mSay(_ e: BotEngine, _ text: String, life: Double = 1.3) {
    e.emitAt(.txt, count: 1, x: 0.7, y: -0.45, vx: 0.14, vy: -0.08, life: life, spread: 0, text: text)
}

/// A buddy's body centre and R at size s, in its own coordinates.
@MainActor
func mFace(_ id: BuddyID, _ s: CGFloat, _ t: CGFloat) -> (R: CGFloat, cy: CGFloat) {
    let d = Buddies.design(id), R = s / 2
    return (R, R * (d.centerOffsetY + d.bob(time: t)))
}

/// A screen-faced buddy's screen, covered by something to show — Chip's visor, Pixel's CRT.
@MainActor
func mOnScreen(_ ctx: GraphicsContext, _ id: BuddyID, _ s: CGFloat, _ t: CGFloat, _ draw: (GraphicsContext, CGRect) -> Void) {
    let (R, cy) = mFace(id, s, t)
    let v = id == .pixel
        ? K.screenRect(R: R, morph: 0, vw: 0.86, vh: 0.60, vy: -0.05, vr: 0.14, mvw: 0.74, mvh: 0.28, mvy: 0.26)
        : K.screenRect(R: R, morph: 0, vw: 0.80, vh: 0.42, vy: -0.02, vr: 0.26, mvw: 0.74, mvh: 0.28, mvy: 0.26)
    var c = ctx
    c.translateBy(x: 0, y: cy)
    let shape = K.roundedRect(v.x, v.y, v.w, v.h, v.r)
    c.fill(shape, with: .color(Color(hex: "#04070A")))
    c.clip(to: shape)
    draw(c, CGRect(x: v.x, y: v.y, width: v.w, height: v.h))
}

/// Luna's hands, as the greeting has always drawn them, in her own colours; `wave` in seconds, -1 when still.
@MainActor
func mLunaHands(_ ctx: GraphicsContext, _ s: CGFloat, _ kL: CGFloat, _ kR: CGFloat, _ wave: CGFloat) {
    let R = s / 2, hw = R, hh = R * 0.95, hb = hh * 2
    let top = Color(hex: BuddyEnvironment.lunaColor("top") ?? "#FBFAF6"), bottom = Color(hex: BuddyEnvironment.lunaColor("bottom") ?? "#C3C1BC")
    if kL > 0.01 {
        let r = hb * 0.15 * kL, hx = mLerp(-hw * 0.35, -hw - hb * 0.22, kL), hy = mLerp(hh * 0.85, hh * 0.62, kL) + (wave >= 0 ? sin(wave * 6) * hb * 0.02 : 0)
        ctx.fill(K.circle(hx, hy, r), with: K.linear([(0, top), (1, bottom)], CGPoint(x: hx + r, y: hy - r), CGPoint(x: hx - r, y: hy + r)))
    }
    if kR > 0.01 {
        let L = hb * 0.40 * kR, T2 = hb * 0.22 * kR
        var hx = mLerp(hw * 0.35, hw + hb * 0.20, kR), hy = mLerp(hh * 0.85, hh * 0.20, kR), ang: CGFloat = -0.61
        if wave >= 0 { let w = wave * .pi * 2 * 2.5; ang += sin(w) * 0.21; hy += sin(w + 0.8) * hb * 0.04; hx += cos(w) * hb * 0.015 }
        var c = ctx
        c.translateBy(x: hx, y: hy); c.rotate(by: .radians(ang))
        c.fill(K.roundedRect(-L / 2, -T2 / 2, L, T2, T2 / 2), with: K.linear([(0, top), (1, bottom)], CGPoint(x: L / 2, y: -T2 / 2), CGPoint(x: -L / 2, y: T2 / 2)))
    }
}
