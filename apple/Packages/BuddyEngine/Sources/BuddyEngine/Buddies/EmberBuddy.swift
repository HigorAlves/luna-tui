import SwiftUI
import LunaDesign

/// Ember, a flame. The whole body takes the state colour — it is the state —
/// and the tip never holds still. Reference: `flame` in buddies.js.
struct EmberBuddy: BuddyDesign {
    let id = BuddyID.ember
    let themeSeed = ThemeSeed(key: "outer", whiteText: true, surface: 0.5)
    public let palette = [
        PaletteEntry(key: "outer", label: "Flame", hex: "#FF7A2E"),
        PaletteEntry(key: "inner", label: "Core", hex: "#FFE9A8"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#3A1206"),
    ]
    let eyes = EyeMetrics(width: 0.23, height: 0.27, spacing: 0.34, pitch: 0)
    var fit: CGFloat { 0.95 }
    var centerOffsetY: CGFloat { 0.16 }
    var signatureEmotes: [BotEmote] { [.flare, .sputter] }

    private let rb: CGFloat = 0.90, tip: CGFloat = 0.50, sigma: CGFloat = 0.42, sway: CGFloat = 0.16, flicker: CGFloat = 0.035
    private let gain: CGFloat = 1, core: CGFloat = 0.56

    /// The flame's tip sways, further out than its edge flickers.
    func restRate(R: CGFloat, tint: CGFloat) -> Double {
        BuddyKit.restRate(speed: max(sway * 2.1 * (rb + tip), flicker * 7.3), R: R)
    }

    func shape(R: CGFloat, morph: CGFloat, time t: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        // Typed step by step: as one expression it ran Xcode 26's type checker out of time.
        let flaring: [BotEmote] = [.flare, .annoyed, .proud]
        let big: EmoteProgress? = emote.flatMap { flaring.contains($0.emote) ? $0 : nil }
        let waveFlare: CGFloat = wave.map { 0.35 * $0.k * abs(sin(6 * $0.w)) } ?? 0
        let emoteFlare: CGFloat = big.map { 0.9 * BuddyKit.env($0.p, 0.15, 0.75) * (1 + 0.15 * sin(t * 30)) } ?? 0
        let flare = waveFlare + emoteFlare
        let a0 = -CGFloat.pi / 2 + sin(t * 2.1) * sway + yaw * 0.2
        let pts: [CGPoint] = (0...96).map { i in
            let a = CGFloat(i) / 96 * .pi * 2, d = a - a0, u = abs(atan2(sin(d), cos(d)))
            let tipK = tip * (1 + flare) * exp(-pow(u / sigma, 2))
            let lick = flicker * sin(3 * a + t * 7.3) * (1 - BuddyKit.smooth(0.3, 1.8, u))
            let r = R * rb * (1 + tipK + lick)
            return CGPoint(x: cos(a) * r, y: sin(a) * r)
        }
        return BuddyGeometry(points: BuddyShape.morph(pts, morph: morph, R: R), rx: R * rb, ry: R * rb)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .flare:
            return EmoteTake(eye: .some(.wide), duration: 1.5) { b, _ in b.emitAt(.ember, count: 9, x: 0, y: -1.1, vx: 0, vy: -0.6, life: 1, spread: 0.9) }
        case .sputter:
            return EmoteTake(eye: .some(.tired), duration: 2.2) { b, _ in
                for p in [BotProp.sx, .sy] {
                    b.anim(p, keys: [TweenKey(target: 0.7, duration: 300, ease: Ease.inOut), TweenKey(target: 0.74, duration: 300, ease: Ease.inOut),
                                     TweenKey(target: 0.68, duration: 300, ease: Ease.inOut), TweenKey(target: 0.72, duration: 400, ease: Ease.lin),
                                     TweenKey(target: 1, duration: 500, ease: Ease.back)])
                }
                b.emitAt(.smoke, count: 3, x: 0, y: -0.9, vx: 0, vy: -0.35, life: 1.4, spread: 0.4)
            }
        case .annoyed:
            return EmoteTake { b, _ in b.emitAt(.ember, count: 5, x: 0, y: -1, vx: 0, vy: -0.5, life: 0.8, spread: 0.6) }
        case .love:
            return EmoteTake { b, _ in b.emitAt(.ember, count: 3, x: 0, y: -1, vx: 0, vy: -0.4, life: 0.9, spread: 0.5) }
        default:
            return nil
        }
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, ry = f.ry
        BuddyKit.corona(ctx, f)
        // No separate wash: the flame is the state colour. It switches over early
        // in the tint ramp, because orange halfway to blue or green is mud.
        let outer = f.taskColor ?? f.palette["outer"].mix(f.stateColor, BuddyKit.smooth(0, 0.3, f.tint) * gain * (1 - m))
        let hot = f.taskColor.map { $0.mix(.white, 0.6) } ?? outer.mix(f.palette["inner"], 0.78)
        ctx.fill(f.path, with: BuddyKit.radial([(0, hot.color()), (0.55, outer.color()), (1, outer.mix(.black, 0.22).color())],
                                                    CGPoint(x: 0, y: ry * 0.3), 0, R * 1.55))
        // the inner flame: the same outline again, smaller and lower
        var inner = ctx
        inner.clip(to: f.path)
        inner.opacity *= 0.6 * (1 - m)
        inner.fill(f.path.applying(CGAffineTransform(translationX: 0, y: ry * 0.36).scaledBy(x: core, y: core)), with: .color(hot.mix(.white, 0.35).color()))
        BuddyKit.cheeks(ctx, f, cy: ry * 0.44, floor: 0, spread: 0.5)
        BuddyKit.bodyEyes(ctx, f, Face(cy: ry * 0.18 + ry * 0.06 * m, tx: f.rx * 0.92, ty: ry * 0.7, ink: f.palette["ink"].color()))
    }
}
