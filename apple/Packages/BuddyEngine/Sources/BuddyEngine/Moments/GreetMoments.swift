import SwiftUI
import LunaDesign

private typealias K = BuddyKit

/// Every buddy's own greeting, ported from moments.js. The island's part is
/// shared — it grows out of the notch, the buddy settles in the middle, the
/// ring and pip appear, and it folds into the compact island — and what
/// happens before the settle is each buddy's own.
@MainActor
public enum GreetMoments: Sendable {
    // The greeting canvas: 640 wide, the card inside the open island.
    public static let card = CGRect(x: 10, y: 36, width: 620, height: 104)
    public static let rest = CGPoint(x: 320, y: 92)
    static let restSize: CGFloat = 96

    public enum T {
        public static let settle: CGFloat = 3.015
        public static let ring: CGFloat = 3.33
        public static let end: CGFloat = 4.14
        public static let collapse: CGFloat = 0.34
    }

    /// Where a buddy comes to rest, for those that need more room (rays, a flame, a pot).
    static func restPose(_ id: BuddyID) -> (p: CGPoint, s: CGFloat) {
        switch id {
        case .sol: (rest, 84)
        case .ember: (CGPoint(x: rest.x, y: 96), 76)
        case .sprout: (CGPoint(x: rest.x, y: 88), 80)
        default: (rest, restSize)
        }
    }

    // MARK: The shared frame

    /// The moment around its own part: the settle, the ring, and the fold into the ear at `tc`.
    public static func pose(_ m: Moment, _ id: BuddyID, t: CGFloat, tc: CGFloat, ear: CGPoint) -> MomentPose {
        let (rp, rs) = restPose(id)
        if t < T.settle && t < tc { return m.pose(t) }
        let a = m.pose(min(t, T.settle))
        let k = Ease.inOut(mSeg(t, T.settle, T.settle + 0.405))
        var p = MomentPose(x: mLerp(a.x, rp.x, k), y: mLerp(a.y, rp.y, k), s: mLerp(a.s, rs, k),
                           sx: mLerp(a.sx, 1, k), sy: mLerp(a.sy, 1, k), rot: mLerp(a.rot, 0, k), alpha: mLerp(a.alpha, 1, k),
                           clipBottom: k > 0.5 ? nil : a.clipBottom, look: CGPoint(x: 0, y: t < T.ring ? 0.25 : 0),
                           eye: t < T.ring && t >= T.settle ? .content : nil)
        if t > tc {
            let from = t < T.settle ? a : p
            let e = Ease.inOut(mSeg(t, tc, tc + T.collapse))
            p = MomentPose(x: mLerp(from.x, ear.x, e), y: mLerp(from.y, ear.y, e), s: mLerp(from.s, 20, e), alpha: from.alpha)
        }
        return p
    }

    /// The buddy's greeting, with the shared cue that brings the ring and pip in.
    public static func moment(_ id: BuddyID) -> Moment {
        var m: Moment
        switch id {
        case .luna: m = luna
        case .chip: m = chip
        case .wisp: m = wisp
        case .miso: m = miso
        case .sol: m = sol
        case .hoot: m = hoot
        case .ember: m = ember
        case .sprout: m = sprout
        case .pixel: m = pixel
        case .kai: m = kai
        case .memo: m = memo
        case .bruk: m = bruk
        }
        m.cues.append(MomentCue(T.ring) { $0.setState(.working) })
        return m
    }

    // MARK: Props

    private static let night = mTable(34, seed: 11) { _, r in
        (x: card.minX + 14 + r() * (card.width - 28), y: card.minY + 8 + r() * card.height * 0.72, s: 1 + r() * 2.2, d: r() * 1.2, f: 2 + r() * 3)
    }

    static func nightSky(_ ctx: GraphicsContext, _ t: CGFloat, _ a: CGFloat) {
        guard a > 0 else { return }
        var c = ctx
        c.opacity *= a
        c.fill(Path(card), with: K.linear([(0, Color(hex: "#0B1230")), (1, Color(hex: "#1A2350"))], CGPoint(x: 0, y: card.minY), CGPoint(x: 0, y: card.maxY)))
        for s in night {
            let k = mSeg(t, 0.36 + s.d, 0.72 + s.d) * (0.55 + 0.45 * sin(t * s.f + s.x))
            c.fill(K.circle(s.x, s.y, s.s * 0.6), with: .color(Color(.sRGB, red: 1, green: 248 / 255, blue: 220 / 255, opacity: max(0, k))))
        }
    }

    // MARK: Luna — moonrise

    public static let luna = Moment(
        title: "Moonrise",
        cues: [MomentCue(1.665) { $0.wave(); mSay($0, "hi!") }, MomentCue(2.475) { $0.triggerEmote(.shine, silent: true) }],
        pose: { t in
            let rise = Ease.out(mSeg(t, 0.495, 1.665)), star = mSeg(t, 1.8, 2.34)
            return MomentPose(x: rest.x, y: mLerp(card.maxY + 56, rest.y - 2, rise), s: restSize, rot: sin(t * 1.7) * 0.05 * (1 - mSeg(t, 1.44, 1.8)),
                              clipBottom: card.maxY,
                              look: t < 1.8 ? CGPoint(x: 0.15, y: -0.55) : t < 2.385 ? CGPoint(x: mLerp(-0.7, 0.8, star), y: -0.4) : .zero)
        },
        back: { ctx, t in
            let night = mSeg(t, 0.18, 0.54) * (1 - mSeg(t, 2.79, 3.33))
            nightSky(ctx, t, night)
            if night > 0 {
                let c = CGPoint(x: rest.x, y: card.maxY + 30)
                ctx.fill(Path(card), with: K.radial([(0, Color(.sRGB, red: 200 / 255, green: 210 / 255, blue: 1, opacity: 0.25 * night * mSeg(t, 0.45, 1.26))),
                                                     (1, Color(.sRGB, red: 200 / 255, green: 210 / 255, blue: 1, opacity: 0))], c, 10, 260))
            }
            let k = mSeg(t, 1.8, 2.34)
            if k > 0 && k < 1 {
                let a = CGPoint(x: 110, y: 52), b = CGPoint(x: 560, y: 92)
                let h = CGPoint(x: mLerp(a.x, b.x, Ease.out(k)), y: mLerp(a.y, b.y, Ease.out(k)))
                let tail = CGPoint(x: mLerp(a.x, b.x, Ease.out(max(0, k - 0.22))), y: mLerp(a.y, b.y, Ease.out(max(0, k - 0.22))))
                var p = Path(); p.move(to: tail); p.addLine(to: h)
                ctx.stroke(p, with: K.linear([(0, Color.white.opacity(0)), (1, Color.white.opacity(0.95))], tail, h), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                mGlow(ctx, h.x, h.y, 6, RGB(1, 1, 1), 0.9)
            }
        },
        behind: { ctx, t, p in
            let kL = mPop(t, 1.62, 0.198) * (1 - mSeg(t, 2.745, 2.97)), kR = mPop(t, 1.656, 0.198) * (1 - mSeg(t, 2.772, 2.997))
            mLunaHands(ctx, p.s, kL, kR, t >= 1.665 && t < 2.97 ? t - 1.665 : -1)
        },
        beats: [(0, "Night falls"), (0.495, "Moonrise"), (1.665, "A shooting star — and a wave"), (2.475, "She shines")])

    // MARK: Chip — boot up

    static let chip = Moment(
        title: "Boot up",
        cues: [MomentCue(1.458) { $0.triggerEmote(.beep, silent: true) }, MomentCue(1.8) { mSay($0, "hello!") },
               MomentCue(2.115) { $0.wave(); $0.hop(2, height: 0.12) }],
        pose: { t in
            let y = t < 0.765 ? mLerp(-30, rest.y, Ease.easeIn(mSeg(t, 0.36, 0.765))) : rest.y + 6 * mBump(t, 0.765, 0.9)
            return MomentPose(x: rest.x, y: y, s: restSize, sy: 1 - 0.1 * mBump(t, 0.765, 0.882), ay: 0.48)
        },
        back: { ctx, t in
            let k = mBump(t, 0.756, 0.945)
            if k > 0 { ctx.fill(Path(CGRect(x: card.minX, y: rest.y + 40, width: card.width, height: 2)), with: .color(Color(.sRGB, red: 124 / 255, green: 196 / 255, blue: 1, opacity: 0.35 * k))) }
        },
        over: { ctx, t, p in
            guard t < 1.575 else { return }
            mOnScreen(ctx, .chip, p.s, t) { c, r in
                guard t >= 0.81 else { return }
                let k = mSeg(t, 0.855, 1.35), scan = r.minY + (t * 2.2).truncatingRemainder(dividingBy: 1) * r.height
                c.fill(Path(CGRect(x: r.minX, y: scan - 2, width: r.width, height: 4)), with: .color(Color(hex: "#7CFFB2").opacity(0.12)))
                c.fill(K.roundedRect(r.minX + r.width * 0.15, r.minY + r.height * 0.62, r.width * 0.7, r.height * 0.14, 2), with: .color(Color(hex: "#7CFFB2").opacity(0.25)))
                c.fill(K.roundedRect(r.minX + r.width * 0.15, r.minY + r.height * 0.62, r.width * 0.7 * k, r.height * 0.14, 2), with: .color(Color(hex: "#7CFFB2")))
                if t > 1.44 { c.fill(Path(r), with: .color(Color.white.opacity(1 - mSeg(t, 1.44, 1.575)))) }
            }
        },
        beats: [(0.36, "Drops in, powered off"), (0.81, "Booting"), (1.44, "Lights on — beep"), (2.07, "Hello")])

    // MARK: Wisp — boo!

    static let wisp = Moment(
        title: "Boo!",
        cues: [MomentCue(1.575) { $0.triggerEmote(.boo, silent: true) },   // the boo says "boo!" itself
               MomentCue(2.205) { $0.triggerEmote(.laugh, silent: true) }],
        pose: { t in
            let boo = mBump(t, 1.548, 1.98)
            return MomentPose(x: rest.x + sin(t * 1.6) * 6 * (1 - mSeg(t, 2.52, 2.97)), y: rest.y + 2 + sin(t * 2.1) * 2 + 4 * boo,
                              s: restSize * mLerp(0.7, 1, Ease.out(mSeg(t, 1.035, 1.44))) * (1 + 0.16 * boo), alpha: mSeg(t, 1.035, 1.35))
        },
        back: { ctx, t in
            let dark = mSeg(t, 0.135, 0.45) * (1 - mSeg(t, 1.665, 2.16))
            if dark > 0 { ctx.fill(Path(card), with: .color(Color(.sRGB, red: 2 / 255, green: 3 / 255, blue: 6 / 255, opacity: 0.92 * dark))) }
        },
        front: { ctx, t, _ in
            let a = mSeg(t, 0.54, 0.765) * (1 - mSeg(t, 1.035, 1.17))
            guard a > 0 else { return }
            let blink = 1 - 0.9 * mBump(t, 0.9, 1.008)
            for sd: CGFloat in [-1, 1] {
                let ex = rest.x + sd * restSize * 0.17, ey = rest.y - restSize * 0.06
                mGlow(ctx, ex, ey, 16, RGB(180 / 255, 200 / 255, 1), 0.35 * a)
                ctx.fill(K.ellipse(ex, ey, 4.2, 5.4 * blink), with: .color(Color(.sRGB, red: 235 / 255, green: 240 / 255, blue: 1, opacity: a)))
            }
        },
        beats: [(0, "The lights go out"), (0.54, "Two eyes in the dark"), (1.08, "Fades in"), (1.575, "Boo!"), (2.205, "Giggles")])

    // MARK: Miso — peekaboo

    static let miso = Moment(
        title: "Peekaboo",
        cues: [MomentCue(2.52) { $0.triggerEmote(.purr, silent: true) }],
        pose: { t in
            var y = mKf(t, [(0.45, 222, Ease.inOut), (0.81, 170, Ease.out), (1.17, 170, Ease.inOut), (1.395, 114, Ease.out), (1.89, 114, Ease.inOut)])
            if t >= 1.89 { y = mArc(t, 1.89, 2.25, 114, rest.y, 26) }
            let rot = t > 0.81 && t < 1.17 ? sin((t - 0.81) * .pi * 2 * 2.5) * 0.07 : 0
            let land = mBump(t, 2.25, 2.412), str = mBump(t, 2.394, 2.835)
            let look = t < 1.395 ? CGPoint(x: 0, y: -0.2) : t < 1.62 ? CGPoint(x: -0.8, y: 0) : t < 1.845 ? CGPoint(x: 0.8, y: 0) : .zero
            return MomentPose(x: rest.x, y: y, s: restSize, sx: 1 + 0.14 * land + 0.24 * str, sy: 1 - 0.16 * land - 0.17 * str, rot: rot, ay: 0.49,
                              clipBottom: card.maxY, look: look, eye: t > 2.394 && t < 2.835 ? .closed : (t < 1.89 && t > 1.17 ? .wide : nil))
        },
        beats: [(0.45, "Ears over the edge"), (1.17, "Eyes check the room"), (1.89, "Hops up"), (2.34, "A long stretch, a purr")])

    // MARK: Bruk — stomp

    static let brukSteps: [CGFloat] = [0.3, 0.7, 1.1, 1.5]

    private static func brukX(_ t: CGFloat) -> CGFloat { mKf(t, [(0.3, -80, Ease.inOut), (1.9, rest.x, Ease.lin)]) }

    static let bruk = Moment(
        title: "Stomp",
        cues: [MomentCue(0) { $0.memory.flags[BrukBuddy.helmetOffFlag] = "1" },
               MomentCue(2.55) { e in
                   e.memory.flags[BrukBuddy.helmetOffFlag] = nil; e.hop(1, height: 0.1)
                   e.emitAt(.txt, count: 1, x: 0.6, y: -0.9, vx: 0.1, vy: -0.2, life: 0.9, text: "clang")
               },
               MomentCue(2.6) { $0.triggerEmote(.flex, silent: true) }],
        pose: { t in
            var y = rest.y, sx: CGFloat = 1, sy: CGFloat = 1, jitter: CGFloat = 0
            for s in brukSteps {
                let land = mBump(t, s + 0.25, s + 0.4)
                y -= 10 * mBump(t, s, s + 0.4); sx += 0.06 * land; sy -= 0.06 * land
                if t > s + 0.25 && t < s + 0.37 { jitter += sin(t * 180) * 2 }
            }
            let look = t < 2.0 ? CGPoint(x: 0.4, y: 0.1) : t < 2.55 ? CGPoint(x: 0, y: -0.6) : .zero
            return MomentPose(x: brukX(t) + jitter, y: y, s: restSize, sx: sx, sy: sy, ay: 0.49, look: look)
        },
        front: { ctx, t, p in
            let foot = rest.y + restSize * 0.49
            for s in brukSteps { mDust(ctx, t, s + 0.25, brukX(t) - 14, foot, n: 4, seed: UInt32(5 + Int((s * 10).rounded()))) }
            // The helmet comes down the notch's own column, so the notch hides it until it emerges: a steady fall, no easing.
            if t >= 2.1 && t < 2.55 { let k = mSeg(t, 2.1, 2.55); brukHelmet(ctx, p.x, mLerp(14, p.y - p.s * 0.40, k), p.s, (1 - k) * 0.12) }
        },
        beats: [(0.3, "Stomps in"), (2.0, "Stops"), (2.1, "The helmet drops out of the notch"), (2.6, "Flex")])

    /// Bruk's helmet as a prop at size S: an iron dome with a rim band and two horns, for the greeting's drop-in.
    static func brukHelmet(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ S: CGFloat, _ rot: CGFloat) {
        var c = ctx
        c.translateBy(x: x, y: y); c.rotate(by: .radians(rot))
        let ax = S * 0.50, ay = S * 0.30, rim = S * 0.08
        for sd: CGFloat in [-1, 1] {
            var horn = Path()
            horn.move(to: CGPoint(x: sd * ax * 0.72, y: ay * 0.1))
            horn.addQuadCurve(to: CGPoint(x: sd * ax * 1.0, y: -ay * 1.9), control: CGPoint(x: sd * ax * 1.2, y: -ay * 0.6))
            horn.addQuadCurve(to: CGPoint(x: sd * ax * 0.5, y: 0), control: CGPoint(x: sd * ax * 1.0, y: -ay * 0.3))
            horn.closeSubpath()
            c.fill(horn, with: .color(Color(hex: "#D9CDB4")))
        }
        var dome = Path()
        dome.addArc(center: .zero, radius: 1, startAngle: .radians(.pi), endAngle: .radians(.pi * 2), clockwise: false, transform: CGAffineTransform(scaleX: ax, y: ay))
        dome.addLine(to: CGPoint(x: ax, y: rim)); dome.addLine(to: CGPoint(x: -ax, y: rim)); dome.closeSubpath()
        c.fill(dome, with: K.linear([(0, Color(hex: "#7B8491")), (1, Color(hex: "#5B6470"))], CGPoint(x: 0, y: -ay), CGPoint(x: 0, y: ay * 0.4)))
        c.fill(K.roundedRect(-ax, 0, ax * 2, rim, rim * 0.4), with: .color(Color(hex: "#2E343D")))
    }

    // MARK: Sol — sunrise

    static let sol = Moment(
        title: "Sunrise",
        cues: [MomentCue(1.575) { $0.triggerEmote(.shine, silent: true) }, MomentCue(1.71) { mSay($0, "morning!") }],
        pose: { t in
            let k = Ease.out(mSeg(t, 0.36, 1.53))
            return MomentPose(x: rest.x, y: mLerp(card.maxY + 60, rest.y, k), s: 84 * mLerp(0.8, 1, k), rot: mLerp(-1.6, 0, k),
                              clipBottom: card.maxY, look: CGPoint(x: 0, y: t < 1.53 ? -0.4 : 0))
        },
        back: { ctx, t in
            let a = mSeg(t, 0.18, 1.08) * (1 - mSeg(t, 2.7, 3.24))
            guard a > 0 else { return }
            ctx.fill(Path(card), with: K.linear([(0, Color(.sRGB, red: 1, green: 170 / 255, blue: 90 / 255, opacity: 0.55 * a)),
                                                 (0.5, Color(.sRGB, red: 240 / 255, green: 110 / 255, blue: 120 / 255, opacity: 0.25 * a)),
                                                 (1, Color(.sRGB, red: 60 / 255, green: 40 / 255, blue: 90 / 255, opacity: 0.2 * a))],
                                                CGPoint(x: 0, y: card.maxY), CGPoint(x: 0, y: card.minY)))
            mGlow(ctx, rest.x, card.maxY + 10, 220 * mSeg(t, 0.27, 1.44), RGB(1, 200 / 255, 120 / 255), 0.45 * a)
        },
        over: { ctx, t, p in
            let k = mSeg(t, 2.115, 2.385) * (1 - mSeg(t, 2.79, 3.015))
            let (R, cy) = mFace(.sol, p.s, t)
            sunglasses(ctx, R, cy, k)
        },
        beats: [(0, "Dawn"), (0.36, "Comes up spinning"), (1.575, "Shines"), (2.115, "Sunglasses on")])

    static func sunglasses(_ ctx: GraphicsContext, _ R: CGFloat, _ cy: CGFloat, _ k: CGFloat) {
        guard k > 0.01 else { return }
        var c = ctx
        c.translateBy(x: 0, y: cy - R * 0.05 - (1 - k) * R * 1.6); c.opacity *= min(1, k * 2)
        for sd: CGFloat in [-1, 1] {
            c.fill(K.roundedRect(sd * R * 0.37 - R * 0.27, -R * 0.17, R * 0.54, R * 0.34, R * 0.14),
                   with: K.linear([(0, Color(hex: "#3B3F4A")), (1, Color(hex: "#0B0D12"))], CGPoint(x: 0, y: -R * 0.16), CGPoint(x: 0, y: R * 0.18)))
            c.fill(K.polygon([CGPoint(x: sd * R * 0.37 - R * 0.18, y: -R * 0.11), CGPoint(x: sd * R * 0.37 - R * 0.04, y: -R * 0.11), CGPoint(x: sd * R * 0.37 - R * 0.16, y: R * 0.06)]),
                   with: .color(Color.white.opacity(0.35)))
        }
        var bridge = Path(); bridge.move(to: CGPoint(x: -R * 0.12, y: -R * 0.06)); bridge.addQuadCurve(to: CGPoint(x: R * 0.12, y: -R * 0.06), control: CGPoint(x: 0, y: -R * 0.13))
        c.stroke(bridge, with: .color(Color(hex: "#0B0D12")), lineWidth: R * 0.06)
    }

    // MARK: Hoot — lands

    static let hoot = Moment(
        title: "Lands",
        cues: [CGFloat(0.4), 0.7, 1.0, 1.3].map { t in MomentCue(t) { $0.wave() } } + [
            MomentCue(1.62) { $0.triggerEmote(.ruffle, silent: true) }, MomentCue(2.115) { mSay($0, "hoo!") },
            MomentCue(2.25) { $0.triggerEmote(.headturn, silent: true) }],
        pose: { t in
            let k = mSeg(t, 0.315, 1.35)
            let x = t < 1.35 ? mLerp(720, rest.x - 6, Ease.out(k)) : rest.x - 6 + 6 * Ease.out(mSeg(t, 1.35, 1.62))
            let y = t < 1.35 ? mLerp(58, rest.y, Ease.easeIn(k)) - sin(k * .pi * 3) * 8 * (1 - k) : rest.y
            let land = mBump(t, 1.35, 1.512)
            return MomentPose(x: x, y: y, s: restSize, sx: 1 + 0.1 * land, sy: 1 - 0.14 * land, rot: t < 1.35 ? -0.18 * (1 - k) : -0.08 * land, ay: 0.53,
                              look: CGPoint(x: t < 1.35 ? -0.6 : 0, y: 0))
        },
        front: { ctx, t, _ in mDust(ctx, t, 1.35, rest.x, rest.y + restSize * 0.53, n: 4, seed: 41) },
        beats: [(0.315, "Flies in"), (1.35, "Lands"), (1.62, "Ruffles"), (2.16, "Hoo — and a head turn")])

    // MARK: Ember — ignite

    static let ember = Moment(
        title: "Ignite",
        cues: [MomentCue(1.44) { $0.triggerEmote(.flare, silent: true) }, MomentCue(2.07) { mSay($0, "hi!") },
               MomentCue(2.475) { $0.triggerEmote(.happy, silent: true) }],
        pose: { t in
            let (rp, rs) = restPose(.ember), g = mEb(mSeg(t, 0.855, 1.395))
            let fl = sin(t * 23) * 0.04 * mSeg(t, 0.855, 1.44) * (1 - mSeg(t, 1.44, 1.8))
            return MomentPose(x: rp.x, y: rp.y, s: rs * max(0.001, g), sx: 1 + fl, sy: 1 - fl, alpha: t > 0.855 ? 1 : 0, ay: 0.53)
        },
        front: { ctx, t, _ in
            let (rp, rs) = restPose(.ember), foot = rp.y + rs * 0.53 - 4
            if t > 0.405 && t < 0.945 {
                let y = t < 0.765 ? mLerp(24, foot, Ease.easeIn(mSeg(t, 0.405, 0.765))) : foot - 6 * mBump(t, 0.765, 0.9)
                mGlow(ctx, rp.x, y, 14, RGB(1, 170 / 255, 60 / 255), 0.9); mGlow(ctx, rp.x, y, 4, RGB(1, 240 / 255, 200 / 255), 1)
            }
            mEmbers(ctx, t, 1.395, 2.88, rp.x, rp.y - 20, spread: 50, n: 26, RGB(1, 170 / 255, 70 / 255))
        },
        beats: [(0.405, "A spark falls"), (0.81, "Catches"), (1.44, "Flares up"), (2.16, "Says hi")])

    // MARK: Sprout — sprouts

    static let sprout = Moment(
        title: "Sprouts",
        cues: [MomentCue(1.35) { $0.triggerEmote(.grow, silent: true) }, MomentCue(1.98) { $0.triggerEmote(.bloom, silent: true) },
               MomentCue(2.34) { mSay($0, "hi!") }],
        pose: { t in
            let (rp, rs) = restPose(.sprout), g = mEb(mSeg(t, 0.675, 1.215))
            let w = sin((t - 0.675) * 16) * 0.05 * mBump(t, 0.9, 1.53)
            return MomentPose(x: rp.x, y: rp.y, s: rs, sx: mLerp(1.3, 1, mSeg(t, 0.675, 1.08)), sy: max(0.02, g), rot: w, alpha: t > 0.675 ? 1 : 0, ay: 0.6,
                              look: CGPoint(x: 0, y: -0.2))
        },
        back: { ctx, t in
            let (rp, rs) = restPose(.sprout), y = rp.y + rs * 0.6
            let k = mSeg(t, 0.36, 0.54) * (1 - mSeg(t, 0.765, 0.99)), tw = sin(t * 40) * 1.5 * mBump(t, 0.45, 0.675)
            if k > 0 {   // a mound of soil: the top half of an ellipse
                var c = ctx
                c.clip(to: Path(CGRect(x: rp.x - 40, y: y - 10, width: 80, height: 10)))
                c.fill(K.ellipse(rp.x + tw, y, 30, 9), with: .color(Color(.sRGB, red: 110 / 255, green: 72 / 255, blue: 40 / 255, opacity: k)))
            }
            let age = t - 0.675
            if age >= 0 && age <= 0.6 {
                for d in mTable(6, seed: 51, { _, r in (a: -0.3 - r() * 2.5, v: 30 + r() * 30) }) {
                    ctx.fill(K.circle(rp.x + cos(d.a) * d.v * age * 2, y + sin(d.a) * d.v * age * 2 + 90 * age * age, 2.4),
                             with: .color(Color(.sRGB, red: 120 / 255, green: 80 / 255, blue: 45 / 255, opacity: 1 - age / 0.6)))
                }
            }
        },
        beats: [(0.36, "Something in the soil"), (0.675, "Shoots up"), (1.35, "Grows"), (1.98, "Flowers")])

    // MARK: Pixel — power on

    static let pixel = Moment(
        title: "Power on",
        cues: [MomentCue(1.548) { $0.triggerEmote(.type, silent: true) }, MomentCue(2.115) { mSay($0, "hi!") },
               MomentCue(2.52) { $0.triggerEmote(.happy, silent: true) }],
        pose: { t in
            let k = Ease.out(mSeg(t, 0.45, 0.702))
            return MomentPose(x: rest.x, y: rest.y, s: restSize, sx: mLerp(1.35, 1, k), sy: max(0.02, k), alpha: t > 0.405 ? 1 : 0)
        },
        front: { ctx, t, _ in
            let k = mBump(t, 0.405, 0.54)
            if k > 0 { ctx.fill(Path(CGRect(x: rest.x - 60, y: rest.y - 1, width: 120, height: 2)), with: .color(Color(.sRGB, red: 230 / 255, green: 1, blue: 240 / 255, opacity: k))) }
        },
        over: { ctx, t, p in
            guard t < 1.548 else { return }
            mOnScreen(ctx, .pixel, p.s, t) { c, r in
                if t < 0.72 { c.fill(Path(r), with: .color(Color(.sRGB, red: 230 / 255, green: 1, blue: 240 / 255, opacity: 1 - mSeg(t, 0.495, 0.72)))); return }
                let typed = String("$ hello".prefix(Int(mSeg(t, 0.765, 1.305) * 7))), cursor = (t * 3).truncatingRemainder(dividingBy: 1) < 0.5 ? "_" : ""
                mText(c, typed + cursor, r.minX + r.width * 0.12, r.midY, size: r.height * 0.34, color: Color(hex: "#7CFFB2"), mono: true)
            }
        },
        beats: [(0.405, "Switches on"), (0.72, "Types hello"), (1.53, "Eyes on"), (2.07, "Hi")])

    // MARK: Kai — wig flip

    static let kai = Moment(
        title: "Wig flip",
        cues: [MomentCue(0.855) { $0.memory.flags[KaiBuddy.wigOffFlag] = "1" }, MomentCue(1.575) { $0.memory.flags[KaiBuddy.wigOffFlag] = nil },
               MomentCue(1.71) { $0.triggerEmote(.glasses, silent: true) }, MomentCue(2.25) { $0.triggerEmote(.wink, silent: true); mSay($0, "hey!") }],
        pose: { t in
            let land = mBump(t, 1.125, 1.278)
            return MomentPose(x: rest.x, y: t < 1.125 ? mArc(t, 0.45, 1.125, 205, rest.y, 44) : rest.y, s: restSize, sx: 1 + 0.08 * land, sy: 1 - 0.12 * land,
                              ay: 0.56, clipBottom: t < 1.125 ? card.maxY : nil, look: CGPoint(x: 0, y: t > 0.855 && t < 1.575 ? -0.8 : 0))
        },
        front: { ctx, t, _ in
            guard t >= 0.855 && t <= 1.575 else { return }
            let k = mSeg(t, 0.855, 1.575), y0 = mArc(0.855, 0.45, 1.125, 205, rest.y, 44) - restSize * 0.5 + 2, y1 = rest.y - restSize * 0.5 + 2
            let x = rest.x + sin(k * .pi) * 52, y = max(70, mLerp(y0, y1, Ease.inOut(k)) - sin(k * .pi) * 14)
            wig(ctx, x, y, restSize, sin(k * .pi * 2 * 1.5) * 0.7 * (1 - k) + 0.1 * k)
        },
        beats: [(0.45, "Jumps up"), (0.855, "The wig flies off"), (1.125, "Lands"), (1.575, "Wig back on"), (1.71, "Fixes his glasses"), (2.25, "Hey!")])

    static func wig(_ ctx: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ S: CGFloat, _ rot: CGFloat) {
        var c = ctx
        c.translateBy(x: x, y: y); c.rotate(by: .radians(rot))
        let ax = S * 0.58, ay = S * 0.36
        let shape = K.polygon((0...60).map { i in
            let a = .pi + CGFloat(i) / 60 * .pi, l = 1 + 0.07 * cos(13 * a)
            return CGPoint(x: cos(a) * ax * l, y: sin(a) * ay * l + ay * 0.3)
        })
        c.fill(shape, with: K.linear([(0, Color(hex: "#6B5141")), (1, Color(hex: "#2A1C15"))], CGPoint(x: 0, y: -ay), CGPoint(x: 0, y: ay)))
        c.stroke(shape, with: .color(Color(.sRGB, red: 1, green: 230 / 255, blue: 210 / 255, opacity: 0.22)), lineWidth: 1.2)
        for i in 0..<6 {
            let a = .pi * 1.15 + CGFloat(i) * 0.14
            c.fill(K.circle(cos(a) * ax * 0.6, sin(a) * ay * 0.6 + ay * 0.1, S * 0.05), with: .color(Color(.sRGB, red: 1, green: 235 / 255, blue: 215 / 255, opacity: 0.16)))
        }
    }

    // MARK: Memo — bends into shape

    static let memo = Moment(
        title: "Bends into shape",
        cues: [MomentCue(0.009) { e in e.memory.flags[MemoBuddy.poseFlag] = "line"; e.memory.flags["poseName"] = "line"; e.memory["poseK"] = 1 },
               MomentCue(0.9) { $0.memory.flags[MemoBuddy.poseFlag] = nil }, MomentCue(1.53) { $0.triggerEmote(.tap, silent: true) }],
        pose: { t in
            MomentPose(x: rest.x - 40, y: t < 0.81 ? mLerp(-40, rest.y, Ease.out(mSeg(t, 0.405, 0.81))) : rest.y, s: restSize,
                       rot: sin(t * 7) * 0.06 * mBump(t, 0.81, 1.44), look: CGPoint(x: t > 1.8 ? 0.5 : 0, y: 0))
        },
        front: { ctx, t, _ in
            let k = mSeg(t, 1.845, 2.025) * (1 - mSeg(t, 2.79, 2.97))
            mBalloon(ctx, rest.x - 8, rest.y - 18, "Hi! It looks like you're starting your day.", k, typed: mSeg(t, 1.89, 2.61))
        },
        beats: [(0.405, "A straight wire drops in"), (0.9, "Bends into a clip"), (1.53, "Taps the glass"), (1.845, "It looks like…")])
}
