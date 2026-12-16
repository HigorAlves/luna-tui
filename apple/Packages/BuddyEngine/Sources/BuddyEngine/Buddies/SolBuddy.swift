import SwiftUI
import LunaDesign

/// Sol, a sun: Luna's counterpart, a small disc inside a ring of rays. The
/// rays turn faster while a session is working and with joy, and pull in at
/// sunset. Reference: `sol` in buddies.js.
struct SolBuddy: BuddyDesign {
    let id = BuddyID.sol
    let themeSeed = ThemeSeed(key: "rayBottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Disc light", hex: "#FFF1B8"),
        PaletteEntry(key: "bottom", label: "Disc shade", hex: "#FFBE3B"),
        PaletteEntry(key: "rayTop", label: "Ray light", hex: "#FFD45E"),
        PaletteEntry(key: "rayBottom", label: "Ray shade", hex: "#FFA51F"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#4A2A08"),
    ]
    let eyes = EyeMetrics(width: 0.22, height: 0.25, spacing: 0.36, pitch: 0.02)
    var signatureEmotes: [BotEmote] { [.shine, .sunset] }

    private let rays = 10, rayIn: CGFloat = 0.72, rayLong: CGFloat = 1.32, rayShort: CGFloat = 1.15, rayW: CGFloat = 0.15
    private let spin: CGFloat = 0.25, gain: CGFloat = 0.5, blush: CGFloat = 0.25

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: 0.80, hh: 0.80, degree: 2.0)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .shine:
            return EmoteTake(eye: .some(.star), duration: 1.8) { b, _ in b.emitRing(.spark, count: 10, r: 1.4, speed: 0.35, life: 1) }
        case .sunset:
            return EmoteTake(eye: .some(.closed), duration: 2.8) { b, _ in
                b.anim(.oy, keys: [TweenKey(target: 0.55, duration: 900, ease: Ease.inOut), TweenKey(target: 0.55, duration: 700, ease: Ease.lin),
                                   TweenKey(target: 0, duration: 900, ease: Ease.back)])
            }
        default:
            return nil
        }
    }

    private func dusk(_ f: BuddyFrame) -> CGFloat { f.playing(.sunset).map { BuddyKit.env($0.p, 0.3, 0.7) } ?? 0 }

    /// How far the rays reach this frame: a wave, a shine, a sunset, a shiver of annoyance.
    private func extension_(_ f: BuddyFrame) -> CGFloat {
        BuddyKit.wag(f.wave, 0.07) + BuddyKit.lift(f.wave) * 0.06 + (f.playing(.shine).map { 0.3 * BuddyKit.env($0.p) } ?? 0)
            - 0.35 * dusk(f) + (f.playing(.annoyed).map { 0.08 * sin(f.time * 40) * BuddyKit.env($0.p) } ?? 0)
    }

    /// The rays turn, faster with the state's tint; their tips travel furthest.
    func restRate(R: CGFloat, tint: CGFloat) -> Double {
        BuddyKit.restRate(speed: (spin + 1.1 * BuddyKit.clamp(tint / 0.7, 0, 1)) * rayLong, R: R)
    }

    private func rayPaths(_ f: BuddyFrame, rotation: CGFloat) -> [Path] {
        let R = f.R, ext = extension_(f)
        return (0..<rays).map { i in
            let reach = (i % 2 == 1 ? rayShort : rayLong) + ext, r0 = R * rayIn, r1 = BuddyKit.lerp(r0, R * reach, 1 - f.morph)
            return BuddyKit.trianglePath(CGPoint(x: -R * rayW, y: r0), CGPoint(x: R * rayW, y: r0), CGPoint(x: 0, y: r1), round: R * 0.05)
                .applying(CGAffineTransform(rotationAngle: rotation + CGFloat(i) / CGFloat(rays) * .pi * 2))
        }
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        rayPaths(f, rotation: f.memory["rot"] ?? 0).reduce(f.path) { $0.union($1) }
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, t = f.time, mem = f.memory
        // The rays turn at a speed set by the state, so the angle is integrated.
        let dt = mem["t"].map { BuddyKit.clamp(t - $0, 0, 0.1) } ?? 0
        mem["t"] = t
        let joy = f.playing(.happy, .laugh, .proud, .shine, .dance, .love)
        let rot = (mem["rot"] ?? 0) + dt * (spin + 1.1 * BuddyKit.clamp(f.tint / 0.7, 0, 1) + (joy.map { 5 * BuddyKit.env($0.p) } ?? 0))
        mem["rot"] = rot
        let dusk = self.dusk(f)
        let (rt, rb) = BuddyKit.trim(f, f.palette["rayTop"], f.palette["rayBottom"])
        let ray = rt.mix(rb, 0.5).mix(RGB(hex: "#FF6A3D"), dusk * 0.7).color()
        BuddyKit.corona(ctx, f)
        for p in rayPaths(f, rotation: rot) { ctx.fill(p, with: .color(ray)) }
        let warm = RGB(hex: "#FF7A3D")
        BuddyKit.fillBody(ctx, f, f.palette["top"].mix(warm, dusk * 0.6), f.palette["bottom"].mix(warm, dusk * 0.8), gain: gain)
        BuddyKit.cheeks(ctx, f, cy: f.ry * 0.26, floor: blush, spread: 0.58)
        let ink = f.palette["ink"].color()
        BuddyKit.bodyEyes(ctx, f, Face(cy: -f.ry * 0.04 + f.ry * 0.18 * m, tx: f.rx, ty: f.ry, ink: ink))
        if R > 9 && m < 0.6 {
            var c = ctx
            c.clip(to: f.path)
            c.opacity *= (1 - m / 0.6) * 0.85
            BuddyKit.drawMouth(c, x: sin(f.yaw) * f.rx * 0.6, y: f.ry * 0.3, w: R * 0.12, R: R, BuddyKit.mouth(f), ink: ink, p: f.emote?.p ?? 0)
        }
    }
}
