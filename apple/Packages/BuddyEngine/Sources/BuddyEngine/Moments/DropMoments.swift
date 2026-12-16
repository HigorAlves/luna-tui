import SwiftUI
import LunaDesign

private typealias K = BuddyKit

/// When a file drop's beats fall, in the moment's own time: the take is the
/// same for everyone; the progress stretches to the real upload.
public struct DropTimes: Sendable {
    public var drop: CGFloat = 2.145
    /// The take ends: the buddy has the file.
    var took: CGFloat = 3.245
    var prog0: CGFloat = 3.355
    var prog1: CGFloat
    public var back: CGFloat { prog1 + 0.77 }
    var choose: CGFloat { prog1 + 1.32 }

    public init(upload: CGFloat) { prog1 = prog0 + upload }

    public func progress(_ t: CGFloat) -> CGFloat { CGFloat(DropScene.progress(at: Double(t), from: Double(prog0), to: Double(prog1))) }
}

/// Every buddy's own file drop, ported from moments.js. The drag and the
/// progress bar are shared; from the drop until the file is safe, the buddy
/// takes it its own way.
@MainActor
public enum DropMoments: Sendable {
    public static let rest = CGPoint(x: 140, y: 104)
    public static let size: CGFloat = 62
    static let floor: CGFloat = 146
    static let choose = CGPoint(x: 60, y: 101)
    static let chooseSize: CGFloat = 56
    /// Where the file is when the take begins: just above the buddy, where the drag left it.
    public static let held = CGPoint(x: rest.x + 8, y: rest.y - 57)

    /// The moment around the buddy's own part: after its success, over to where the choices show it.
    public static func pose(_ m: Moment, t: CGFloat, _ T: DropTimes) -> MomentPose {
        guard t >= T.back else { return m.pose(t) }
        let a = m.pose(T.back), k = Ease.inOut(mSeg(t, T.back, T.choose))
        return MomentPose(x: mLerp(a.x, choose.x, k), y: mLerp(a.y, choose.y, k), s: mLerp(a.s, chooseSize, k),
                          sx: mLerp(a.sx, 1, k), sy: mLerp(a.sy, 1, k), rot: mLerp(a.rot, 0, k), alpha: mLerp(a.alpha, 1, k),
                          look: CGPoint(x: 0.6, y: 0))
    }

    public static func moment(_ id: BuddyID, _ T: DropTimes) -> Moment {
        switch id {
        case .luna: luna(T)
        case .chip: chip(T)
        case .wisp: wisp(T)
        case .miso: miso(T)
        case .sol: sol(T)
        case .hoot: hoot(T)
        case .ember: ember(T)
        case .sprout: sprout(T)
        case .pixel: pixel(T)
        case .kai: kai(T)
        case .memo: memo(T)
        case .bruk: bruk(T)
        }
    }

    private static func toward(_ p: CGPoint, from o: CGPoint, _ dx: CGFloat = 60, _ dy: CGFloat = 50) -> CGPoint {
        CGPoint(x: mClamp((p.x - o.x) / dx, -1, 1), y: mClamp((p.y - o.y) / dy, -1, 1))
    }

    // MARK: Luna — gravity well

    public static func luna(_ T: DropTimes) -> Moment {
        func orbit(_ t: CGFloat) -> (p: CGPoint, sc: CGFloat, rot: CGFloat, front: Bool) {
            let k = mSeg(t, T.drop, T.took), a0 = atan2(held.y - rest.y, held.x - rest.x), a = a0 + Ease.easeIn(k) * .pi * 2 * 1.6
            let r = mLerp(hypot(held.x - rest.x, held.y - rest.y), 4, Ease.easeIn(k))
            return (CGPoint(x: rest.x + cos(a) * r, y: rest.y + sin(a) * r * 0.62), mLerp(1, 0.18, Ease.easeIn(k)), a + .pi / 2, sin(a) > 0)
        }
        return Moment(
            title: "Gravity well",
            cues: [MomentCue(T.took) { $0.triggerEmote(.spin, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.shine, silent: true) }],
            pose: { t in
                let o = orbit(t)
                return MomentPose(x: rest.x, y: rest.y + sin(t * 2) * 1.5, s: size, look: t < T.took ? toward(o.p, from: rest, 50, 40) : CGPoint(x: 0, y: -0.1),
                                  eye: t < T.took ? .wide : t < T.prog1 ? .content : nil)
            },
            back: { ctx, t in
                let o = orbit(t)
                if t >= T.drop && t < T.took && !o.front { mDoc(ctx, o.p.x, o.p.y, o.sc, o.rot * 0.3) }
            },
            front: { ctx, t, _ in
                let o = orbit(t)
                if t >= T.drop && t < T.took && o.front { mDoc(ctx, o.p.x, o.p.y, o.sc, o.rot * 0.3) }
                mSparkles(ctx, t, T.took, rest.x + 8, rest.y - 6, 7, 26)
                let p = T.progress(t), on = mSeg(t, T.prog0 - 0.22, T.prog0), out = mSeg(t, T.prog1, T.prog1 + 0.77)
                if on > 0 && out < 1 {
                    for i in 0..<30 {
                        let a = CGFloat(i) / 30 * .pi * 2 + t * 0.6, lit = CGFloat(i) / 30 < p, r = 46 + out * 40
                        mGlow(ctx, rest.x + cos(a) * r, rest.y + sin(a) * r * 0.55, lit ? 4.2 : 2.4,
                              lit ? RGB(1, 240 / 255, 190 / 255) : RGB(150 / 255, 160 / 255, 190 / 255), (lit ? 0.95 : 0.35) * on * (1 - out))
                    }
                }
                mSparkles(ctx, t, T.prog1, rest.x, rest.y, 10, 50, Color(hex: "#FFF4C2"), 0.9, seed: 9)
            },
            beats: [(T.drop, "Pulled into orbit"), (T.took, "Lands in a crater"), (T.prog0, "Stardust gathers"), (T.prog1, "She shines")])
    }

    // MARK: Chip — scan and save

    static func chip(_ T: DropTimes) -> Moment {
        let at = CGPoint(x: rest.x + 74, y: rest.y - 11), antenna = CGPoint(x: rest.x, y: rest.y - 46)
        func file(_ t: CGFloat) -> (p: CGPoint, sc: CGFloat) {
            if t < T.drop + 0.22 { let k = Ease.inOut(mSeg(t, T.drop, T.drop + 0.22)); return (CGPoint(x: mLerp(held.x, at.x, k), y: mLerp(held.y, at.y, k)), 1) }
            if t < T.drop + 0.847 { return (CGPoint(x: at.x, y: at.y + sin(t * 6) * 2), 1) }
            let k = Ease.easeIn(mSeg(t, T.drop + 0.847, T.took)); return (CGPoint(x: mLerp(at.x, antenna.x, k), y: mLerp(at.y, antenna.y, k)), mLerp(1, 0.1, k))
        }
        return Moment(
            title: "Scan and save",
            cues: [MomentCue(T.drop + 0.275) { $0.triggerEmote(.beep, silent: true) }, MomentCue(T.took) { $0.hop(1, height: 0.14) },
                   MomentCue(T.prog1) { $0.triggerEmote(.beep, silent: true) }, MomentCue(T.prog1 + 0.275) { $0.triggerEmote(.happy, silent: true) }],
            pose: { t in
                MomentPose(x: rest.x, y: rest.y, s: size, look: t < T.took ? toward(file(t).p, from: rest) : .zero)
            },
            front: { ctx, t, _ in
                guard t >= T.drop && t <= T.took + 0.011 else { return }
                let f = file(t)
                if t > T.drop + 0.275 && t < T.drop + 0.847 {
                    let k = (t - T.drop - 0.275) / 0.572, y = at.y - 22 + (k * 2).truncatingRemainder(dividingBy: 1) * 44
                    ctx.fill(K.polygon([CGPoint(x: rest.x + 14, y: rest.y - 4), CGPoint(x: at.x - 19, y: y - 3), CGPoint(x: at.x - 19, y: y + 3)]), with: .color(Color(hex: "#7CFFB2").opacity(0.18)))
                    mDoc(ctx, f.p.x, f.p.y, f.sc)
                    ctx.fill(Path(CGRect(x: at.x - 20, y: y - 1, width: 40, height: 2)), with: .color(Color(hex: "#7CFFB2").opacity(0.9)))
                    return
                }
                mDoc(ctx, f.p.x, f.p.y, f.sc)
                if t > T.took - 0.077 { mGlow(ctx, antenna.x, antenna.y, 12, RGB(124 / 255, 1, 178 / 255), 1 - mSeg(t, T.took - 0.077, T.took + 0.011)) }
            },
            over: { ctx, t, p in
                guard t >= T.prog0 - 0.11 && t < T.prog1 + 0.495 else { return }
                mOnScreen(ctx, .chip, p.s, t) { c, r in
                    if t < T.prog1 {
                        c.fill(K.roundedRect(r.minX + r.width * 0.12, r.minY + r.height * 0.4, r.width * 0.76, r.height * 0.22, 2), with: .color(Color(hex: "#7CFFB2").opacity(0.25)))
                        c.fill(K.roundedRect(r.minX + r.width * 0.12, r.minY + r.height * 0.4, r.width * 0.76 * T.progress(t), r.height * 0.22, 2), with: .color(Color(hex: "#7CFFB2")))
                    } else {
                        mCheck(c, 0, r.minY + r.height * 0.5, r.height * 0.62, Color(hex: "#7CFFB2"), width: 2.2)
                    }
                }
            },
            beats: [(T.drop, "Holds it up"), (T.drop + 0.275, "Scans it"), (T.drop + 0.847, "Pulls it in"), (T.prog0, "Progress on the visor"), (T.prog1, "Saved — beep")])
    }

    // MARK: Wisp — through and through

    static func wisp(_ T: DropTimes) -> Moment {
        func file(_ t: CGFloat) -> (p: CGPoint, sc: CGFloat, rot: CGFloat) {
            let k = Ease.inOut(mSeg(t, T.drop, T.drop + 0.605))
            return (CGPoint(x: mLerp(held.x, rest.x, k) + sin(t * 3) * 2 * k, y: mLerp(held.y, rest.y + 4, k)), mLerp(1, 0.62, k), sin(t * 1.7) * 0.25 * k)
        }
        return Moment(
            title: "Through and through",
            cues: [MomentCue(T.drop + 0.55) { $0.triggerEmote(.surprised, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.boo, silent: true) },
                   MomentCue(T.prog1 + 0.385) { $0.triggerEmote(.laugh, silent: true) }],
            pose: { t in
                MomentPose(x: rest.x, y: rest.y + sin(t * 2) * 2, s: size, alpha: t > T.drop + 0.495 && t < T.prog1 + 0.33 ? 0.82 : 1,
                           look: t < T.drop + 0.55 ? toward(file(t).p, from: rest) : CGPoint(x: 0, y: -0.3))
            },
            front: { ctx, t, _ in
                guard t >= T.drop else { return }
                let f = file(t), p = T.progress(t), a = t < T.drop + 0.495 ? 1 : 0.55 * (1 - p)
                if a > 0.01 { mDoc(ctx, f.p.x, f.p.y, f.sc, f.rot, a) }
                if t > T.prog0 && t < T.prog1 + 1.1 {
                    for w in mTable(10, seed: 31, { _, r in (d: r() * (T.prog1 - T.prog0), x: (r() - 0.5) * 26) }) {
                        let age = t - T.prog0 - w.d
                        guard age >= 0, age <= 1.1, T.prog0 + w.d <= T.prog1 else { continue }
                        var curl = Path()
                        for i in 0...8 {
                            let u = CGFloat(i) / 8, pt = CGPoint(x: rest.x + w.x + sin(u * 5 + age * 6) * 4, y: rest.y - 10 - age * 34 - u * 10)
                            if i == 0 { curl.move(to: pt) } else { curl.addLine(to: pt) }
                        }
                        ctx.stroke(curl, with: .color(Color(.sRGB, red: 236 / 255, green: 240 / 255, blue: 1, opacity: (1 - age / 1.1) * 0.95)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }
                }
                mSparkles(ctx, t, T.prog1, rest.x, rest.y, 8, 40, Color(hex: "#E6ECFF"), 0.8, seed: 13)
            },
            beats: [(T.drop, "Drifts in"), (T.drop + 0.605, "Inside the ghost"), (T.prog0, "Dissolves into wisps"), (T.prog1, "Boo!")])
    }

    // MARK: Miso — if it fits

    static func catBox(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat, _ a: CGFloat, front: Bool) {
        guard k > 0.01 else { return }
        let w = 64 * k, h = 30 * k
        var c = ctx
        c.opacity *= a; c.translateBy(x: x, y: y)
        if !front {
            let flap = Color(hex: "#A8784A")
            c.fill(K.polygon([CGPoint(x: -w / 2, y: -h), CGPoint(x: -w / 2 - 10 * k, y: -h - 12 * k), CGPoint(x: -w / 2 + 16 * k, y: -h - 10 * k), CGPoint(x: -w / 2 + 20 * k, y: -h)]), with: .color(flap))
            c.fill(K.polygon([CGPoint(x: w / 2, y: -h), CGPoint(x: w / 2 + 10 * k, y: -h - 12 * k), CGPoint(x: w / 2 - 16 * k, y: -h - 10 * k), CGPoint(x: w / 2 - 20 * k, y: -h)]), with: .color(flap))
            return
        }
        c.fill(K.roundedRect(-w / 2, -h, w, h, 3 * k), with: K.linear([(0, Color(hex: "#D9A66B")), (1, Color(hex: "#B98450"))], CGPoint(x: 0, y: -h), .zero))
        c.fill(Path(CGRect(x: -w / 2, y: -h, width: w, height: 4 * k)), with: .color(Color.black.opacity(0.12)))
        var tape = Path(); tape.move(to: CGPoint(x: -w * 0.18, y: -h * 0.55)); tape.addLine(to: CGPoint(x: w * 0.18, y: -h * 0.55))
        c.stroke(tape, with: .color(Color(.sRGB, red: 90 / 255, green: 55 / 255, blue: 25 / 255, opacity: 0.45)), lineWidth: 1.2)
    }

    static func miso(_ T: DropTimes) -> Moment {
        let box = CGPoint(x: rest.x + 74, y: floor), sitY = floor - 34
        let pounce = T.drop + 0.385, sits = T.drop + 0.737, out = T.prog1 + 0.33
        func file(_ t: CGFloat) -> (p: CGPoint, rot: CGFloat) {
            let k = mSeg(t, T.drop, T.drop + 0.363)
            return (CGPoint(x: mLerp(held.x, box.x, k), y: mLerp(held.y, box.y - 21, Ease.easeIn(k))), k * 0.6)
        }
        return Moment(
            title: "If it fits",
            cues: [MomentCue(sits) { $0.triggerEmote(.surprised, silent: true) }, MomentCue(T.prog0) { $0.triggerEmote(.purr, silent: true) },
                   MomentCue(T.prog0 + 1.155) { $0.triggerEmote(.purr, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.love, silent: true) }],
            pose: { t in
                var x = rest.x, y = rest.y, sx: CGFloat = 1, sy: CGFloat = 1
                if t < pounce { let w = sin(t * 34) * 0.05; sx = 1.08 + w; sy = 0.9 }
                else if t < sits { x = mLerp(rest.x, box.x, Ease.inOut(mSeg(t, pounce, sits))); y = mArc(t, pounce, sits, rest.y, sitY, 30) }
                else if t < out { x = box.x + (t > T.prog0 && t < T.prog1 ? sin(t * 60) * 0.6 : 0); y = sitY + mBump(t, sits, sits + 0.18) * 5 }
                else { x = mLerp(box.x, rest.x + 14, Ease.inOut(mSeg(t, out, T.back))); y = mArc(t, out, T.back, sitY, rest.y, 26) }
                return MomentPose(x: x, y: y, s: size, sx: sx, sy: sy, ay: 0.49, look: t < pounce ? toward(file(t).p, from: CGPoint(x: x, y: y), 80, 60) : .zero,
                                  eye: t < sits ? .wide : (t > T.prog0 && t < T.prog1 ? .content : nil))
            },
            back: { ctx, t in catBox(ctx, box.x, box.y, mEb(mSeg(t, sits - 0.1, sits + 0.13)), 1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.99), front: false) },
            front: { ctx, t, _ in
                if t >= T.drop && t < sits - 0.02 { let f = file(t); mDoc(ctx, f.p.x, f.p.y, mLerp(1, 0.8, mSeg(t, sits - 0.17, sits - 0.02)), f.rot, 1 - mSeg(t, sits - 0.12, sits - 0.02)) }
                catBox(ctx, box.x, box.y, mEb(mSeg(t, sits - 0.1, sits + 0.13)), 1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.99), front: true)
                if t > T.prog0 && t < T.prog1 + 0.22 {
                    let fade = mSeg(t, T.prog0, T.prog0 + 0.33) * (1 - mSeg(t, T.prog1, T.prog1 + 0.22))
                    for i in 0..<3 {
                        let u = (t * 1.4 + CGFloat(i) / 3).truncatingRemainder(dividingBy: 1)
                        var arc = Path(); arc.addArc(center: CGPoint(x: box.x + 30, y: box.y - 52), radius: 6 + u * 12, startAngle: .radians(-0.8), endAngle: .radians(0.8), clockwise: false)
                        ctx.stroke(arc, with: .color(Color(.sRGB, red: 1, green: 214 / 255, blue: 170 / 255, opacity: (1 - u) * 0.7 * fade)), lineWidth: 1.6)
                    }
                }
            },
            approach: { p, t, locked in
                guard locked else { return }
                let w = sin(t * 34) * 0.05
                p.ay = 0.49; p.sy = 0.9; p.sx = 1.08 + w; p.rot += w * 0.4   // crouched, wiggling, ready
            },
            beats: [(T.drop, "The file lands"), (pounce, "Pounce"), (sits, "If it fits, Miso sits"), (T.prog0, "Purring"), (T.prog1, "Happy cat"), (out, "Hops out")])
    }

    // MARK: Bruk — smash

    static func bruk(_ T: DropTimes) -> Moment {
        let slab = CGPoint(x: rest.x + 66, y: floor), fistUp = T.drop + 0.4, smash = T.drop + 0.75
        func file(_ t: CGFloat) -> (p: CGPoint, rot: CGFloat) {
            let k = mSeg(t, T.drop, T.drop + 0.363)
            return (CGPoint(x: mLerp(held.x, slab.x, k), y: mLerp(held.y, slab.y - 21, Ease.easeIn(k))), k * 0.3)
        }
        return Moment(
            title: "Smash",
            cues: [MomentCue(smash) { $0.triggerEmote(.surprised, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.flex, silent: true) }],
            pose: { t in
                let j: CGFloat = t > smash && t < smash + 0.15 ? sin(t * 200) * 3 : 0
                let look = t < smash ? CGPoint(x: mClamp((file(t).p.x - rest.x) / 80, -1, 1), y: 0.6) : CGPoint(x: 0.5, y: 0.4)
                return MomentPose(x: rest.x + j, y: rest.y, s: size, ay: 0.49, look: look,
                                  eye: t > smash - 0.05 && t < smash + 0.3 ? .wide : (t > T.prog0 && t < T.prog1 ? .happy : nil))
            },
            front: { ctx, t, _ in
                let fade = 1 - mSeg(t, T.back, T.back + 0.4)
                if t >= T.drop && t < smash { let f = file(t); mDoc(ctx, f.p.x, f.p.y, 1, f.rot, 1) }
                else if t >= smash { let k = mEb(mSeg(t, smash, smash + 0.12)); brukSlab(ctx, slab.x, slab.y - 2, mLerp(1, 1.3, k), mLerp(1, 0.18, k), fade) }
                if t >= fistUp && t < smash + 0.14 {
                    let up = Ease.out(mSeg(t, fistUp, fistUp + 0.2)), down = Ease.easeIn(mSeg(t, fistUp + 0.2, smash)), a = 1 - mSeg(t, smash + 0.03, smash + 0.14)
                    let fx = slab.x - 8, fy = mLerp(rest.y - 6, slab.y - 72, up) + down * 46
                    brukArm(ctx, CGPoint(x: rest.x + size * 0.42, y: rest.y + size * 0.12), CGPoint(x: fx, y: fy), size, a)
                    brukFist(ctx, fx, fy, size, a)
                }
                mDust(ctx, t, smash, slab.x, slab.y, n: 5, seed: 11)
            },
            beats: [(T.drop, "The file lands"), (fistUp, "Fist up"), (smash, "Smash"), (T.prog0, "Flat"), (T.prog1, "Proud")])
    }

    /// The forearm from the body's side to the fist.
    static func brukArm(_ ctx: GraphicsContext, _ from: CGPoint, _ to: CGPoint, _ S: CGFloat, _ a: CGFloat) {
        var c = ctx
        c.opacity *= a
        var p = Path(); p.move(to: from)
        p.addQuadCurve(to: to, control: CGPoint(x: (from.x + to.x) / 2 + S * 0.1, y: min(from.y, to.y) - S * 0.1))
        c.stroke(p, with: .color(Color(hex: "#5E9E4A")), style: StrokeStyle(lineWidth: S * 0.17, lineCap: .round))
    }

    /// A green fist, knuckles up, at size S.
    static func brukFist(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ S: CGFloat, _ a: CGFloat) {
        var c = ctx
        c.translateBy(x: x, y: y); c.opacity *= a
        c.fill(K.roundedRect(-S * 0.14, -S * 0.14, S * 0.28, S * 0.28, S * 0.07), with: .color(Color(hex: "#5E9E4A")))
        var k = Path()
        for i: CGFloat in [-1, 0, 1] { k.move(to: CGPoint(x: i * S * 0.075, y: -S * 0.12)); k.addLine(to: CGPoint(x: i * S * 0.075, y: -S * 0.04)) }
        c.stroke(k, with: .color(Color.black.opacity(0.28)), style: StrokeStyle(lineWidth: S * 0.03, lineCap: .round))
    }

    /// The flattened file: the doc's paper as a slab, squashed to sy.
    static func brukSlab(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ sx: CGFloat, _ sy: CGFloat, _ a: CGFloat) {
        guard a > 0.01 else { return }
        let w = 34 * sx, h = 42 * sy
        var c = ctx
        c.translateBy(x: x, y: y); c.opacity *= a
        c.fill(K.roundedRect(-w / 2, -h, w, h, min(3, h / 2)), with: .color(Color(hex: "#F4F4F6")))
        c.fill(K.roundedRect(-w * 0.32, -h * 0.6, w * 0.64, max(1.2, h * 0.16), 1), with: .color(Color(hex: "#3B82F6")))
    }

    // MARK: Sol — sunbathe

    static func sol(_ T: DropTimes) -> Moment {
        func file(_ t: CGFloat) -> (p: CGPoint, sc: CGFloat, warm: CGFloat) {
            let up = Ease.inOut(mSeg(t, T.drop, T.drop + 0.495)), sink = Ease.easeIn(mSeg(t, T.drop + 0.715, T.took))
            return (CGPoint(x: mLerp(held.x, rest.x, up), y: mLerp(mLerp(held.y, rest.y - 50, up), rest.y, sink)), mLerp(1, 0.15, sink), mSeg(t, T.drop + 0.33, T.drop + 0.66))
        }
        return Moment(
            title: "Sunbathe",
            cues: [MomentCue(T.took) { $0.triggerEmote(.happy, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.shine, silent: true) }],
            pose: { t in
                let p = T.progress(t), spin = t > T.prog0 ? (t - T.prog0) * 0.5 * (1 - mSeg(t, T.prog1, T.back)) : 0
                return MomentPose(x: rest.x, y: rest.y, s: size, rot: spin, look: t < T.took ? toward(file(t).p, from: rest) : .zero,
                                  eye: t > T.prog0 && t < T.prog1 && p > 0.1 ? .content : nil)
            },
            front: { ctx, t, _ in
                let f = file(t)
                if t >= T.drop && t < T.took {
                    if f.warm > 0 { mGlow(ctx, f.p.x, f.p.y, 34, RGB(1, 200 / 255, 110 / 255), 0.5 * f.warm) }
                    mDoc(ctx, f.p.x, f.p.y + sin(t * 9) * f.warm * 1.2, f.sc, 0, 1, tint: f.warm > 0.5 ? Color(hex: "#FFD27A") : nil)
                }
                let on = mSeg(t, T.prog0 - 0.22, T.prog0) * (1 - mSeg(t, T.prog1 + 0.44, T.back)), p = T.progress(t)
                if on > 0 {
                    for i in 0..<12 {
                        let a = CGFloat(i) / 12 * .pi * 2 - .pi / 2, lit = CGFloat(i) / 12 < p + 1e-6 && p > 0, r0: CGFloat = 40, r1: CGFloat = 48 + (lit ? 4 : 0)
                        var ray = Path(); ray.move(to: CGPoint(x: rest.x + cos(a) * r0, y: rest.y + sin(a) * r0)); ray.addLine(to: CGPoint(x: rest.x + cos(a) * r1, y: rest.y + sin(a) * r1))
                        ctx.stroke(ray, with: .color(lit ? Color(.sRGB, red: 1, green: 214 / 255, blue: 120 / 255, opacity: on) : Color.white.opacity(0.14 * on)),
                                   style: StrokeStyle(lineWidth: lit ? 3 : 2, lineCap: .round))
                    }
                }
                mSparkles(ctx, t, T.prog1, rest.x, rest.y, 10, 54, Color(hex: "#FFE29A"), 0.9, seed: 17)
            },
            beats: [(T.drop, "Floats into the light"), (T.drop + 0.495, "Warms to gold"), (T.drop + 0.715, "Into the core"), (T.prog0, "Rays light up"), (T.prog1, "Shines")])
    }

    // MARK: Hoot — catch and nest

    static func nest(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) {
        guard k > 0.01 else { return }
        var c = ctx
        c.translateBy(x: x, y: y); c.scaleBy(x: k, y: k)
        var bowl = c   // the bottom half of an ellipse
        bowl.clip(to: Path(CGRect(x: -32, y: -6, width: 64, height: 12)))
        bowl.fill(K.ellipse(0, -6, 30, 10), with: .color(Color(hex: "#7A5230")))
        for i in 0..<9 {
            var twig = Path(); twig.move(to: CGPoint(x: -30 + CGFloat(i) * 7, y: -8 + CGFloat(i % 2) * 3)); twig.addLine(to: CGPoint(x: -20 + CGFloat(i) * 7, y: -2 - CGFloat(i % 3)))
            c.stroke(twig, with: .color(Color(hex: "#A0703F")), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

    static func hoot(_ T: DropTimes) -> Moment {
        let nestAt = CGPoint(x: rest.x + 68, y: floor), sitY = floor - 40
        let caught = T.drop + 0.385, onNest = T.drop + 0.88, off = T.prog1 + 0.33
        func pose(_ t: CGFloat) -> MomentPose {
            var x = rest.x, y = rest.y
            if t < caught { let k = Ease.out(mSeg(t, T.drop, caught)); x = mLerp(rest.x, rest.x + 44, k); y = mLerp(rest.y, rest.y - 42, k) }
            else if t < onNest { let k = Ease.inOut(mSeg(t, caught, onNest)); x = mLerp(rest.x + 44, nestAt.x, k); y = mArc(t, caught, onNest, rest.y - 42, sitY, 8) }
            else if t < off { x = nestAt.x; y = sitY + sin(t * 2) * 0.8 }
            else { x = mLerp(nestAt.x, rest.x + 10, Ease.inOut(mSeg(t, off, T.back))); y = mArc(t, off, T.back, sitY, rest.y, 18) }
            let blink = t > T.prog0 && t < T.prog1 && (t - T.prog0).truncatingRemainder(dividingBy: 1.1) < 0.35
            return MomentPose(x: x, y: y, s: size, sy: t > onNest && t < off ? 0.94 : 1, rot: t < caught ? -0.15 * mBump(t, T.drop, caught) : 0, ay: 0.53,
                              look: t < caught ? CGPoint(x: 0.6, y: -0.5) : t < onNest ? CGPoint(x: 0, y: 0.6) : .zero, eye: blink ? .content : nil)
        }
        return Moment(
            title: "Catch and nest",
            cues: [MomentCue(T.drop + 0.055) { $0.wave() }, MomentCue(caught) { $0.wave() }, MomentCue(T.prog1) { $0.triggerEmote(.proud, silent: true) }],
            pose: pose,
            back: { ctx, t in nest(ctx, nestAt.x, nestAt.y, mEb(mSeg(t, caught + 0.05, caught + 0.3)) * (1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.935))) },
            front: { ctx, t, _ in
                if t >= T.drop && t < onNest - 0.13 {
                    if t < caught { let k = mSeg(t, T.drop, caught); mDoc(ctx, mLerp(held.x, rest.x + 48, k), mLerp(held.y, rest.y - 16, Ease.easeIn(k))) }
                    else { let p = pose(t); mDoc(ctx, p.x + 2, p.y + 24, 0.7, 0.3) }
                }
                let p = T.progress(t)
                if t >= onNest - 0.13 && t < T.prog1 + 0.055 {
                    let wob = sin(t * 14) * 0.12 * p * mBump((t * 1.3).truncatingRemainder(dividingBy: 1), 0.2, 0.6)
                    var egg = ctx
                    egg.translateBy(x: nestAt.x + 12, y: nestAt.y - 12); egg.rotate(by: .radians(wob))
                    egg.fill(K.ellipse(0, -7, 8, 10), with: .color(Color(hex: "#F7F1E3")))
                    egg.fill(Path(CGRect(x: -5, y: -6, width: 10, height: 2.4)), with: .color(Color(hex: "#3B82F6").opacity(0.85)))
                }
                if t >= T.prog1 {
                    let k = mSeg(t, T.prog1, T.prog1 + 0.385)
                    var chick = ctx
                    chick.opacity *= 1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.935)
                    chick.translateBy(x: nestAt.x + 12, y: nestAt.y - 16 - 6 * mEb(k)); chick.scaleBy(x: mEb(k), y: mEb(k))
                    chick.fill(K.circle(0, 0, 9), with: .color(Color(hex: "#FFD84D")))
                    mCheck(chick, 0, 0, 9, Color(hex: "#16181E"), width: 2)
                    mSparkles(ctx, t, T.prog1, nestAt.x + 12, nestAt.y - 18, 6, 22, Color(hex: "#FFE680"), 0.7, seed: 19)
                }
            },
            beats: [(T.drop, "Swoops"), (caught, "Catches it"), (caught + 0.25, "Into the nest"), (T.prog0, "Keeps it warm"), (T.prog1, "It hatches")])
    }

    // MARK: Ember — turned to gold

    static func ember(_ T: DropTimes) -> Moment {
        func file(_ t: CGFloat) -> (p: CGPoint, sc: CGFloat, gold: CGFloat) {
            let k = Ease.inOut(mSeg(t, T.drop, T.drop + 0.385)), sh = Ease.easeIn(mSeg(t, T.drop + 0.715, T.drop + 0.935)), fall = Ease.easeIn(mSeg(t, T.drop + 0.935, T.took))
            return (CGPoint(x: mLerp(held.x, rest.x, k), y: mLerp(mLerp(held.y, rest.y - 52, k), rest.y - 10, fall)), mLerp(1, 0.12, sh), mSeg(t, T.drop + 0.385, T.drop + 0.715))
        }
        return Moment(
            title: "Turned to gold",
            cues: [MomentCue(T.took) { $0.triggerEmote(.happy, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.flare, silent: true) }],
            pose: { t in
                let tall = 1 + 0.22 * T.progress(t) * (1 - mSeg(t, T.prog1 + 0.33, T.back))
                return MomentPose(x: rest.x, y: rest.y, s: size, sx: 1 - 0.06 * (tall - 1), sy: tall, ay: 0.53, look: t < T.took ? toward(file(t).p, from: rest) : .zero)
            },
            front: { ctx, t, _ in
                let f = file(t)
                if t >= T.drop && t < T.took {
                    if f.gold > 0 { mGlow(ctx, f.p.x, f.p.y, 30, RGB(1, 200 / 255, 80 / 255), 0.55 * f.gold) }
                    if f.sc > 0.2 { mDoc(ctx, f.p.x, f.p.y, f.sc, 0, 1, tint: f.gold > 0.4 ? Color(hex: "#FFD98A") : nil) }
                    else { mGlow(ctx, f.p.x, f.p.y, 8, RGB(1, 210 / 255, 120 / 255), 1) }
                }
                mEmbers(ctx, t, T.prog0, T.prog1, rest.x, rest.y - 26, spread: 30, n: 22, RGB(1, 170 / 255, 70 / 255), seed: 23)
                mEmbers(ctx, t, T.prog1, T.prog1 + 0.33, rest.x, rest.y - 20, spread: 70, n: 18, RGB(1, 200 / 255, 90 / 255), seed: 29)
            },
            beats: [(T.drop, "Hovers over the flame"), (T.drop + 0.385, "Glows gold"), (T.drop + 0.715, "An ember"), (T.drop + 0.935, "Drops in"), (T.prog0, "Burns taller"), (T.prog1, "Flares")])
    }

    // MARK: Sprout — plant it

    static func pot(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) {
        guard k > 0.01 else { return }
        var c = ctx
        c.translateBy(x: x, y: y); c.scaleBy(x: k, y: k)
        c.fill(K.polygon([CGPoint(x: -14, y: -20), CGPoint(x: 14, y: -20), CGPoint(x: 10, y: 0), CGPoint(x: -10, y: 0)]), with: .color(Color(hex: "#C8693F")))
        c.fill(K.roundedRect(-16, -24, 32, 6, 2), with: .color(Color(hex: "#B25A33")))
        c.fill(K.ellipse(0, -23, 12, 2.6), with: .color(Color(hex: "#5A3A22")))
    }

    static func sprout(_ T: DropTimes) -> Moment {
        let potAt = CGPoint(x: rest.x + 66, y: floor), soil = floor - 23
        return Moment(
            title: "Plant it",
            cues: [MomentCue(T.drop + 0.66) { $0.triggerEmote(.happy, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.bloom, silent: true) }],
            pose: { t in
                MomentPose(x: rest.x, y: rest.y, s: size, rot: t > T.prog0 && t < T.prog0 + 1.265 ? 0.1 : 0, ay: 0.6,
                           look: t < T.drop + 0.715 ? CGPoint(x: 0.8, y: 0.4) : CGPoint(x: 0.7, y: 0.1))
            },
            front: { ctx, t, _ in
                let k = mEb(mSeg(t, T.drop, T.drop + 0.275)), p = T.progress(t)
                var c = ctx
                c.opacity *= 1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.935)
                if t >= T.drop && t < T.drop + 0.605 {
                    let m = mSeg(t, T.drop, T.drop + 0.385), sink = mSeg(t, T.drop + 0.385, T.drop + 0.605)
                    var d = c
                    d.clip(to: Path(CGRect(x: 0, y: 0, width: 640, height: soil)))
                    mDoc(d, mLerp(held.x, potAt.x, m), mLerp(held.y, floor - 34, Ease.easeIn(m)) + sink * 30, mLerp(1, 0.6, m))
                }
                let stem = 30 * Ease.out(p)
                if t > T.prog0 && stem > 0.5 {
                    var s = Path(); s.move(to: CGPoint(x: potAt.x, y: soil)); s.addQuadCurve(to: CGPoint(x: potAt.x, y: soil - stem), control: CGPoint(x: potAt.x + 3, y: soil - stem * 0.5))
                    c.stroke(s, with: .color(Color(hex: "#4CAF50")), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    for (at, sd) in [(CGFloat(0.35), CGFloat(-1)), (0.65, 1)] where p > at {
                        let lk = mEb(mSeg(p, at, at + 0.15))
                        var leaf = c
                        leaf.translateBy(x: potAt.x, y: soil - stem * at * 1.1); leaf.rotate(by: .radians(sd * 0.8)); leaf.scaleBy(x: lk, y: lk)
                        leaf.fill(K.ellipse(sd * 5, 0, 6, 3), with: .color(Color(hex: "#66BB6A")))
                    }
                }
                if t > T.prog1 {
                    let bk = mEb(mSeg(t, T.prog1, T.prog1 + 0.385))
                    var f = c
                    f.translateBy(x: potAt.x, y: soil - 30); f.scaleBy(x: bk, y: bk)
                    for i in 0..<5 {
                        let an = CGFloat(i) / 5 * .pi * 2
                        var petal = f; petal.translateBy(x: cos(an) * 5, y: sin(an) * 5); petal.rotate(by: .radians(an))
                        petal.fill(K.ellipse(0, 0, 4.5, 3), with: .color(Color(hex: "#F48FB1")))
                    }
                    f.fill(K.circle(0, 0, 3), with: .color(Color(hex: "#FFD54F")))
                }
                pot(c, potAt.x, potAt.y, k)
                if t > T.prog0 && t < T.prog0 + 1.375 {
                    let ck = mSeg(t, T.prog0, T.prog0 + 0.275) * (1 - mSeg(t, T.prog0 + 1.1, T.prog0 + 1.375))
                    var can = c
                    can.opacity *= ck; can.translateBy(x: rest.x + 34, y: rest.y - 22); can.rotate(by: .radians(0.45))
                    can.fill(K.roundedRect(-10, -7, 20, 14, 4), with: .color(Color(hex: "#4FC3F7")))
                    can.fill(Path(CGRect(x: 9, y: -4, width: 10, height: 3)), with: .color(Color(hex: "#4FC3F7")))
                    for i in 0..<4 {
                        let u = (t * 1.8 + CGFloat(i) / 4).truncatingRemainder(dividingBy: 1)
                        c.fill(K.ellipse(rest.x + 52 + u * 8, rest.y - 16 + u * 36, 1.4, 2.8), with: .color(Color(.sRGB, red: 125 / 255, green: 195 / 255, blue: 1, opacity: 0.9 * (1 - u) * ck)))
                    }
                }
            },
            beats: [(T.drop, "Into the pot"), (T.drop + 0.605, "Planted"), (T.prog0, "Watered — a seedling grows"), (T.prog1, "It blooms")])
    }

    // MARK: Pixel — cp

    static func miniTerm(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ lines: [String], _ chars: CGFloat, _ k: CGFloat) {
        guard k > 0.01 else { return }
        let w: CGFloat = 122, h: CGFloat = 54
        var c = ctx
        c.translateBy(x: x, y: y); c.scaleBy(x: k, y: k)
        c.fill(K.roundedRect(-w / 2, -h / 2, w, h, 7), with: .color(Color(hex: "#0E1116")))
        c.fill(K.roundedRect(-w / 2, -h / 2, w, 12, 7), with: .color(Color(hex: "#262B33")))
        c.fill(Path(CGRect(x: -w / 2, y: -h / 2 + 6, width: w, height: 6)), with: .color(Color(hex: "#262B33")))
        for (i, col) in ["#FF5F57", "#FEBC2E", "#28C840"].enumerated() { c.fill(K.circle(-w / 2 + 8 + CGFloat(i) * 8, -h / 2 + 6, 2.2), with: .color(Color(hex: col))) }
        var n = Int(chars)
        for (i, l) in lines.enumerated() {
            let shown = String(l.prefix(max(0, n))); n -= l.count + 2
            mText(c, shown, -w / 2 + 7, -h / 2 + 21 + CGFloat(i) * 11, size: 7.6, color: l.hasPrefix("done") ? Color(hex: "#7CFFB2") : Color(hex: "#C8F7DC"), mono: true)
        }
    }

    static func pixel(_ T: DropTimes) -> Moment {
        @MainActor func name() -> String { BuddyEnvironment.droppedFileName() }
        return Moment(
            title: "cp",
            cues: [MomentCue(T.drop + 0.495) { $0.triggerEmote(.type, silent: true) }, MomentCue(T.prog0 + 0.66) { $0.triggerEmote(.type, silent: true) },
                   MomentCue(T.prog1) { $0.triggerEmote(.happy, silent: true) }],
            pose: { t in
                let k = mSeg(t, T.drop, T.drop + 0.495)
                return MomentPose(x: rest.x, y: rest.y, s: size, look: t < T.drop + 0.495 ? CGPoint(x: mClamp((mLerp(held.x, rest.x, k) - rest.x) / 60, -1, 1), y: -0.5) : CGPoint(x: 0.8, y: -0.2))
            },
            front: { ctx, t, _ in
                if t >= T.drop && t < T.drop + 0.495 { let k = Ease.easeIn(mSeg(t, T.drop, T.drop + 0.495)); mDoc(ctx, mLerp(held.x, rest.x, k), mLerp(held.y, rest.y - 4, k), mLerp(1, 0.1, k)) }
                let open = mEb(mSeg(t, T.drop + 0.44, T.drop + 0.715)) * (1 - mSeg(t, T.back - 0.11, T.back + 0.165))
                guard open > 0 else { return }
                let p = T.progress(t), n = Int((p * 8).rounded())
                var lines = ["$ cp \(name()) ~/luna", t < T.prog0 ? "" : "[" + String(repeating: "#", count: n) + String(repeating: ".", count: 8 - n) + "] \(Int(p * 100))%"]
                if t >= T.prog1 { lines.append("done ✓") }
                let typed = (t - T.drop - 0.55) * 34 + (t >= T.prog0 ? 40 : 0) + (t >= T.prog1 ? 20 : 0)
                miniTerm(ctx, rest.x + 94, rest.y - 17, lines, typed, open)
            },
            beats: [(T.drop, "Into the screen"), (T.drop + 0.495, "Types the command"), (T.prog0, "An ASCII progress bar"), (T.prog1, "done ✓")])
    }

    // MARK: Kai — keepie-uppie

    static func kai(_ T: DropTimes) -> Moment {
        let head = rest.y - size * 0.5 - 18, net = CGPoint(x: rest.x + 94, y: floor)
        // Headers through the take and the progress, then one into the net as it finishes.
        let last = T.prog1 - 0.22, first = T.drop + 0.385
        let count = max(2, Int(((last - first) / 0.55).rounded()))
        let heads = (0..<count).map { first + CGFloat($0) * (last - first) / CGFloat(count) }
        func file(_ t: CGFloat) -> (p: CGPoint, rot: CGFloat) {
            if t < first { return (CGPoint(x: mLerp(held.x, rest.x, mSeg(t, T.drop, first)), y: mLerp(held.y, head, Ease.easeIn(mSeg(t, T.drop, first)))), (t - T.drop) * 3) }
            for (i, a) in heads.enumerated() {
                let b = i + 1 < heads.count ? heads[i + 1] : last
                if t < b { return (CGPoint(x: rest.x + sin(CGFloat(i) * 1.7) * 3, y: mArc(t, a, b, head, head, 34)), (t - a) * 4) }
            }
            let k = mSeg(t, last, last + 0.25)
            return (CGPoint(x: mLerp(rest.x, net.x, k), y: mArc(t, last, last + 0.25, head, net.y - 16, 24)), k * 6)
        }
        return Moment(
            title: "Keepie-uppie",
            cues: [MomentCue(T.prog1) { $0.triggerEmote(.dance, silent: true); mSay($0, "goal!") }],
            pose: { t in
                var hop: CGFloat = 0
                for h in heads + [last] { hop = max(hop, mBump(t, h - 0.1, h + 0.1)) }
                return MomentPose(x: rest.x, y: rest.y - 6 * hop, s: size, rot: -0.06 * hop, ay: 0.56,
                                  look: t < last + 0.25 ? CGPoint(x: mClamp((file(t).p.x - rest.x) / 60, -1, 1), y: -0.7) : .zero)
            },
            back: { ctx, t in
                let a = mSeg(t, T.drop + 0.275, T.drop + 0.605) * (1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.935)), rip = mBump(t, last + 0.23, last + 0.55)
                guard a > 0 else { return }
                var c = ctx
                c.opacity *= a
                var frame = Path()
                frame.move(to: CGPoint(x: net.x - 18, y: net.y)); frame.addLine(to: CGPoint(x: net.x - 18, y: net.y - 34))
                frame.addLine(to: CGPoint(x: net.x + 22, y: net.y - 34)); frame.addLine(to: CGPoint(x: net.x + 22, y: net.y))
                c.stroke(frame, with: .color(Color.white.opacity(0.75)), lineWidth: 2)
                var mesh = Path()
                for i in 1..<6 { mesh.move(to: CGPoint(x: net.x - 18 + CGFloat(i) * 6.6, y: net.y - 34)); mesh.addLine(to: CGPoint(x: net.x - 18 + CGFloat(i) * 6.6 + rip * 3, y: net.y)) }
                for i in 1..<5 { mesh.move(to: CGPoint(x: net.x - 18, y: net.y - 34 + CGFloat(i) * 6.8)); mesh.addLine(to: CGPoint(x: net.x + 22, y: net.y - 34 + CGFloat(i) * 6.8 + rip * 2)) }
                c.stroke(mesh, with: .color(Color.white.opacity(0.22)), lineWidth: 1)
            },
            front: { ctx, t, _ in
                guard t >= T.drop && t <= T.prog1 + 0.715 else { return }
                let f = file(t)
                mDoc(ctx, f.p.x, f.p.y, 0.62, f.rot, 1 - mSeg(t, T.prog1 + 0.275, T.prog1 + 0.715))
            },
            beats: [(T.drop, "Lands on his head"), (first, "Keepie-uppie"), (last, "Header into the net"), (T.prog1, "Goal!")])
    }

    // MARK: Memo — clip it

    static func paperStack(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ n: Int, _ k: CGFloat, _ a: CGFloat) {
        guard k > 0.01 else { return }
        let w: CGFloat = 52, h: CGFloat = 66
        var c = ctx
        c.opacity *= a; c.translateBy(x: x, y: y); c.scaleBy(x: k, y: k)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var s = c
            s.translateBy(x: CGFloat(i) * 4, y: -CGFloat(i) * 2); s.rotate(by: .radians(CGFloat(i) * 0.03))
            s.fill(K.roundedRect(-w / 2 + 3, -h + 4, w, h, 3), with: .color(Color.black.opacity(0.18)))
            s.fill(K.roundedRect(-w / 2, -h, w, h, 3), with: .color(Color(hex: "#FFFEF8")))
            var lines = Path()
            for j in 1..<8 { lines.move(to: CGPoint(x: -w / 2 + 4, y: -h + CGFloat(j) * h / 8)); lines.addLine(to: CGPoint(x: w / 2 - 4, y: -h + CGFloat(j) * h / 8)) }
            s.stroke(lines, with: .color(Color(.sRGB, red: 96 / 255, green: 165 / 255, blue: 250 / 255, opacity: 0.45)), lineWidth: 1)
        }
    }

    static func memo(_ T: DropTimes) -> Moment {
        let page = CGPoint(x: rest.x + 74, y: floor), top = floor - 66 + 3
        let hop = T.drop + 0.55, on = T.drop + 0.99, off = T.prog1 + 0.33
        return Moment(
            title: "Clip it",
            cues: [MomentCue(on) { $0.triggerEmote(.proud, silent: true) }, MomentCue(T.prog1) { $0.triggerEmote(.wink, silent: true) }],
            pose: { t in
                var x = rest.x, y = rest.y
                if t > hop && t < on { x = mLerp(rest.x, page.x, Ease.inOut(mSeg(t, hop, on))); y = mArc(t, hop, on, rest.y, top, 24) }
                else if t >= on && t < off { x = page.x; y = top + 2 * mBump(t, on, on + 0.15) }
                else if t >= off { x = mLerp(page.x, rest.x + 10, Ease.inOut(mSeg(t, off, T.back))); y = mArc(t, off, T.back, top, rest.y, 20) }
                return MomentPose(x: x, y: y, s: size, look: t < hop ? CGPoint(x: 0.8, y: 0.3) : CGPoint(x: 0, y: 0.2))
            },
            back: { ctx, t in
                paperStack(ctx, page.x, page.y, 1 + Int(T.progress(t) * 3.01), mEb(mSeg(t, T.drop + 0.165, T.drop + 0.495)), 1 - mSeg(t, T.prog1 + 0.605, T.prog1 + 0.935))
            },
            front: { ctx, t, _ in
                if t >= T.drop && t < T.drop + 0.33 {
                    let k = mSeg(t, T.drop, T.drop + 0.33)
                    mDoc(ctx, mLerp(held.x, page.x, k), mLerp(held.y, page.y - 33, k), mLerp(1, 1.3, k), 0, 1 - mSeg(t, T.drop + 0.165, T.drop + 0.33))
                }
                let b = mSeg(t, T.prog1 + 0.055, T.prog1 + 0.22) * (1 - mSeg(t, T.prog1 + 0.495, T.prog1 + 0.715))
                mBalloon(ctx, page.x + 18, page.y - 74, "Filed!", b)
            },
            beats: [(T.drop, "Becomes a page"), (hop, "Clipped"), (T.prog0, "The stack grows"), (T.prog1, "Filed")])
    }
}
