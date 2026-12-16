import SwiftUI
import LunaDesign

/// Wisp, a ghost: a dome over a rippling scalloped hem, two arm nubs. It
/// floats, and its hem never stops moving. Reference: `ghost` in buddies.js.
struct WispBuddy: BuddyDesign {
    let id = BuddyID.wisp
    let themeSeed = ThemeSeed(key: "bottom", floor: 0.1)
    public let palette = [
        PaletteEntry(key: "top", label: "Body top", hex: "#FFFFFF"),
        PaletteEntry(key: "bottom", label: "Body bottom", hex: "#D3DBF0"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#1B2033"),
    ]
    let eyes = EyeMetrics(width: 0.24, height: 0.32, spacing: 0.33, pitch: 0.04)
    var centerOffsetY: CGFloat { 0.02 }
    var signatureEmotes: [BotEmote] { [.boo, .vanish] }

    private let hw: CGFloat = 0.96, hh: CGFloat = 1.0, degTop: CGFloat = 2.3, degBottom: CGFloat = 5
    private let hem: CGFloat = 0.17, scallops: CGFloat = 3, flutter: CGFloat = 2.2, float: CGFloat = 0.045
    private let alpha: CGFloat = 0.95, gain: CGFloat = 0.85, blush: CGFloat = 0.18

    func bob(time t: CGFloat) -> CGFloat { sin(t * 1.7) * float }

    /// The hem's scallops travel sideways faster than the float rises.
    func restRate(R: CGFloat, tint: CGFloat) -> Double {
        BuddyKit.restRate(speed: max(flutter * hw / (.pi * scallops), 1.7 * float), R: R)
    }

    func shape(R: CGFloat, morph: CGFloat, time t: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        let w = R * hw, h = R * hh
        let pts: [CGPoint] = (0...96).map { i in
            let a = CGFloat(i) / 96 * .pi * 2, ca = cos(a), sa = sin(a), e = 2 / (sa > 0 ? degBottom : degTop)
            let px = w * (ca >= 0 ? pow(ca, e) : -pow(-ca, e))
            var py = h * (sa >= 0 ? pow(sa, e) : -pow(-sa, e))
            // the hem: scallops cut up into the skirt, travelling sideways
            if sa > 0 { py -= R * hem * (0.5 - 0.5 * cos(px / w * .pi * scallops + t * flutter)) * BuddyKit.smooth(0.45, 0.95, sa) }
            return CGPoint(x: px, y: py)
        }
        return BuddyGeometry(points: BuddyShape.morph(pts, morph: morph, R: R), rx: w, ry: h)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        func k(_ t: CGFloat, _ ms: CGFloat, _ e: @escaping (CGFloat) -> CGFloat) -> TweenKey { TweenKey(target: t, duration: ms, ease: e) }
        switch emote {
        case .boo:
            return EmoteTake(eye: .some(.wide), duration: 1.5) { b, _ in
                b.anim(.sy, keys: [k(1.22, 200, Ease.back), k(1.22, 700, Ease.lin), k(1, 400, Ease.inOut)])
                b.anim(.sx, keys: [k(0.9, 200, Ease.back), k(0.9, 700, Ease.lin), k(1, 400, Ease.inOut)])
                b.anim(.oy, keys: [k(-0.18, 200, Ease.out), k(-0.18, 700, Ease.lin), k(0, 400, Ease.inOut)])
                b.emitAt(.txt, count: 1, x: 0.7, y: -0.95, vx: 0.1, vy: -0.2, life: 1.2, text: "boo!", size: 0.2)
            }
        case .vanish:
            return EmoteTake(eye: .some(.closed), duration: 2.2)
        default:
            return nil
        }
    }

    /// The two arms; both go up on boo and surprise, the right one waves.
    private func arms(_ f: BuddyFrame) -> [(CGAffineTransform, Path)] {
        let R = f.R, hs = BuddyKit.hardware(R: R, morph: f.morph)
        guard hs > 0.01 else { return [] }
        let both = f.playing(.boo, .surprised), upB = both.map { BuddyKit.env($0.p, 0.12, 0.7) } ?? 0
        return [-1.0, 1.0].map { (sd: CGFloat) -> (CGAffineTransform, Path) in
            let up = max(sd > 0 ? BuddyKit.lift(f.wave) : 0, upB)
            let t = CGAffineTransform(translationX: sd * (f.rx + R * 0.02 + R * 0.06 * up), y: f.ry * 0.12 - R * 0.34 * up)
                .rotated(by: sd * 0.5 + (sd > 0 ? BuddyKit.wag(f.wave, 0.5) : 0))
                .scaledBy(x: hs, y: hs)
            return (t, BuddyKit.ellipse(0, 0, R * 0.20, R * 0.13))
        }
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        arms(f).reduce(f.path) { $0.union($1.1.applying($1.0)) }
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        var c = ctx
        // vanish: fades almost to nothing and back
        if let vn = f.playing(.vanish) { c.opacity *= 1 - 0.92 * BuddyKit.env(vn.p, 0.3, 0.7) }
        BuddyKit.corona(c, f)
        let (top, bottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
        for (t, arm) in arms(f) { c.fill(arm.applying(t), with: .color(top.mix(bottom, 0.6).color())) }
        var body = c
        if f.taskColor == nil { body.opacity *= alpha }
        BuddyKit.fillBody(body, f, f.palette["top"], f.palette["bottom"], gain: gain)
        BuddyKit.cheeks(c, f, cy: f.ry * 0.16, floor: blush)
        BuddyKit.bodyEyes(c, f, Face(cy: -f.ry * 0.10 + f.ry * 0.2 * f.morph, tx: f.rx * 0.92, ty: f.ry * 0.8, ink: f.palette["ink"].color()))
    }
}
