import SwiftUI
import LunaDesign

/// Hoot, an owl: ear tufts, big eyes in pale facial discs, a beak, wings. A
/// wing lifts to wave; the head turns all the way round. Reference: `owl` in
/// buddies.js.
struct HootBuddy: BuddyDesign {
    let id = BuddyID.hoot
    let themeSeed = ThemeSeed(key: "bottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Feathers light", hex: "#C99A6B"),
        PaletteEntry(key: "bottom", label: "Feathers shade", hex: "#7E5636"),
        PaletteEntry(key: "discColor", label: "Face discs", hex: "#F6E8CF"),
        PaletteEntry(key: "beak", label: "Beak", hex: "#F2A33A"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#2A1A10"),
    ]
    let eyes = EyeMetrics(width: 0.27, height: 0.32, spacing: 0.40, pitch: 0.10)
    var fit: CGFloat { 0.98 }
    var centerOffsetY: CGFloat { 0.08 }
    var signatureEmotes: [BotEmote] { [.headturn, .ruffle] }

    private let tuftH: CGFloat = 0.36, tuftX: CGFloat = 0.52, discR: CGFloat = 0.43, gain: CGFloat = 0.4

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: 0.98, hh: 0.98, degree: 2.6)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .headturn:
            return EmoteTake(eye: .some(.wide), duration: 2.4) { b, _ in
                b.anim(.yaw, keys: [TweenKey(target: .pi, duration: 750, ease: Ease.inOut), TweenKey(target: .pi, duration: 450, ease: Ease.lin),
                                    TweenKey(target: .pi * 2, duration: 750, ease: Ease.inOut)]) { [weak b] in
                    b?.yaw = 0; b?.tgYaw = 0
                }
            }
        case .ruffle:
            return EmoteTake(eye: .some(.closed), duration: 1.4) { b, _ in
                var keys = (0..<8).map { TweenKey(target: $0 % 2 == 1 ? 1.02 : 1.12, duration: 70, ease: Ease.inOut) }
                keys.append(TweenKey(target: 1, duration: 200, ease: Ease.out))
                b.anim(.sx, keys: keys)
                b.emitAt(.feather, count: 4, x: 0, y: -0.3, vx: 0, vy: -0.25, life: 1.4, spread: 1.2, grav: 0.25)
                b.wave()
            }
        default:
            return nil
        }
    }

    private func tufts(_ f: BuddyFrame) -> [Path] {
        let R = f.R, perk = f.playing(.surprised, .confused), k = 1 + 0.4 * (perk.map { BuddyKit.env($0.p, 0.1, 0.7) } ?? 0)
        return [-1.0, 1.0].map { (sd: CGFloat) in
            BuddyKit.trianglePath(CGPoint(x: -R * 0.20, y: R * 0.14), CGPoint(x: R * 0.20, y: R * 0.14), CGPoint(x: sd * R * 0.15, y: -R * tuftH), round: R * 0.06)
                .applying(CGAffineTransform(translationX: sd * f.rx * tuftX, y: -f.ry * 0.84).rotated(by: f.yaw * 0.1).scaledBy(x: 1 - f.morph, y: (1 - f.morph) * k))
        }
    }

    private func wings(_ f: BuddyFrame) -> [Path] {
        let R = f.R, hs = BuddyKit.hardware(R: R, morph: f.morph)
        guard hs > 0.01 else { return [] }
        return [-1.0, 1.0].map { (sd: CGFloat) in
            let up = sd > 0 ? BuddyKit.lift(f.wave) : 0
            return BuddyKit.ellipse(0, R * 0.36, R * 0.19, R * 0.40)
                .applying(CGAffineTransform(translationX: sd * f.rx * 0.9, y: -f.ry * 0.02)
                    .rotated(by: -sd * (0.20 + up * 0.95) + (sd > 0 ? -BuddyKit.wag(f.wave, 0.32) : 0)).scaledBy(x: hs, y: hs))
        }
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        (tufts(f) + wings(f)).reduce(f.path) { $0.union($1) }
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph
        let (top, bottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
        let dark = top.mix(bottom, 0.85).color()
        BuddyKit.corona(ctx, f)
        for p in tufts(f) + wings(f) { ctx.fill(p, with: .color(dark)) }
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: gain)
        let pale = f.taskColor.map { $0.mix(.white, 0.72) } ?? f.palette["discColor"]
        let fy = -f.ry * 0.10 + f.ry * 0.16 * m, tx = f.rx * 0.95, ty = f.ry * 0.6, a = 1 - m
        let ey = fy - sin(eyes.pitch + f.pitch) * ty
        var face = ctx
        face.clip(to: f.path)
        // belly — on the front, so it goes round the back with the head turn
        var belly = face
        belly.opacity *= 0.5 * a * BuddyKit.clamp(cos(f.yaw) * 2, 0, 1)
        belly.fill(BuddyKit.ellipse(0, f.ry * 0.62, R * 0.50, R * 0.40), with: .color(pale.color()))
        // The facial discs sit on the head's surface; facing away, they go round the back.
        var discs = face
        discs.opacity *= a
        for sd: CGFloat in [-1, 1] {
            let ang = sd * eyes.spacing + f.yaw
            guard cos(ang) >= -0.15 else { continue }
            discs.fill(BuddyKit.ellipse(sin(ang) * tx, ey, R * discR * max(0.2, cos(ang)), R * discR), with: .color(pale.color()))
        }
        BuddyKit.bodyEyes(ctx, f, Face(cy: fy, tx: tx, ty: ty, ink: f.palette["ink"].color()))
        if a > 0.02 && cos(f.yaw) > 0 {
            let bx = sin(f.yaw) * tx, by = ey + R * 0.26
            var c = face
            c.opacity *= a
            BuddyKit.triangle(c, CGPoint(x: bx - R * 0.07, y: by - R * 0.06), CGPoint(x: bx + R * 0.07, y: by - R * 0.06), CGPoint(x: bx, y: by + R * 0.10),
                                  round: R * 0.03, fill: f.palette["beak"].color())
        }
    }
}
