import SwiftUI
import LunaDesign

/// Bruk, an orc: a green head with a heavy brow, two lower tusks, pointed
/// ears and a horned iron helmet. The brow drops when something is wrong;
/// the helmet comes off for the greeting and tips forward on a flex.
/// Reference: `orc` in buddies.js.
struct BrukBuddy: BuddyDesign {
    let id = BuddyID.bruk
    let themeSeed = ThemeSeed(key: "bottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Skin light", hex: "#8FC06C"),
        PaletteEntry(key: "bottom", label: "Skin shade", hex: "#5E9E4A"),
        PaletteEntry(key: "iron", label: "Helmet", hex: "#5B6470"),
        PaletteEntry(key: "ironDark", label: "Helmet shade", hex: "#2E343D"),
        PaletteEntry(key: "horn", label: "Horns", hex: "#EADFC8"),
        PaletteEntry(key: "tusk", label: "Tusks", hex: "#F4EEDD"),
        PaletteEntry(key: "brow", label: "Brow", hex: "#466F38"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#1E1A14"),
    ]
    let eyes = EyeMetrics(width: 0.22, height: 0.24, spacing: 0.34, pitch: 0.02)
    var fit: CGFloat { 0.84 }
    var centerOffsetY: CGFloat { 0.14 }
    var signatureEmotes: [BotEmote] { [.flex] }
    /// Set by the greeting while the helmet is still on its way down.
    static let helmetOffFlag = "helmetOff"

    private let hw: CGFloat = 1.02, hh: CGFloat = 0.92, degree: CGFloat = 2.6
    private let earX: CGFloat = 0.78, earL: CGFloat = 0.42, earW: CGFloat = 0.16
    private let browY: CGFloat = 0.30, browH: CGFloat = 0.09
    private let tuskH: CGFloat = 0.34, tuskW: CGFloat = 0.11, tuskX: CGFloat = 0.34
    private let capY: CGFloat = 0.38, rim: CGFloat = 0.10, hornL: CGFloat = 0.45, hornW: CGFloat = 0.11
    private let gain: CGFloat = 0.45, blush: CGFloat = 0.12
    private static let low: Set<BotState> = [.error, .ratelimit, .sleeping, .dizzy]

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: hw, hh: hh, degree: degree)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        func k(_ t: CGFloat, _ ms: CGFloat, _ e: @escaping (CGFloat) -> CGFloat = Ease.out) -> TweenKey { TweenKey(target: t, duration: ms, ease: e) }
        guard emote == .flex else { return nil }
        return EmoteTake(eye: .some(.happy), duration: 1.8) { b, _ in
            b.anim(.sx, keys: [k(1.18, 160), k(1.18, 1100, Ease.lin), k(1, 400, Ease.inOut)])
            b.anim(.sy, keys: [k(0.9, 160), k(0.9, 1100, Ease.lin), k(1, 400, Ease.inOut)])
            b.emitAt(.txt, count: 1, x: 0.7, y: -0.75, vx: 0.2, vy: -0.2, life: 0.9, text: "hrr!")
        }
    }

    // MARK: Parts

    /// How much Bruk is flexing: the emote's own arc, or held while a session has finished (like Sprout's flower).
    private func flexK(_ f: BuddyFrame) -> CGFloat {
        let take = f.playing(.flex).map { BuddyKit.env($0.p, 0.15, 0.75) } ?? 0
        return max(take, f.memory.eased("flexed", f.state == .finished ? 1 : 0, rate: 0.15))
    }

    /// How far the helmet has tipped forward: the flex does it.
    private func helmetTip(_ f: BuddyFrame) -> CGFloat { flexK(f) * 0.18 }

    /// Each ear's placement: out to the side and a little up; wags on a wave, droops with the scowl.
    private func earTransforms(_ f: BuddyFrame, scowl: CGFloat) -> [(CGFloat, CGAffineTransform)] {
        [-1.0, 1.0].map { (sd: CGFloat) in
            (sd, CGAffineTransform(translationX: sd * f.rx * earX, y: -f.ry * 0.22)
                .rotated(by: sd * (-0.35 + scowl * 0.45) + (sd > 0 ? BuddyKit.wag(f.wave, 0.3) : 0) + f.yaw * 0.1)
                .scaledBy(x: 1 - f.morph, y: 1 - f.morph))
        }
    }

    private func earPath(_ f: BuddyFrame, _ sd: CGFloat) -> Path {
        let R = f.R
        return BuddyKit.trianglePath(CGPoint(x: -R * earW, y: R * 0.16), CGPoint(x: R * earW, y: R * 0.16), CGPoint(x: sd * R * earL, y: -R * 0.1), round: R * 0.05)
    }

    private func innerEarPath(_ f: BuddyFrame, _ sd: CGFloat) -> Path {
        let R = f.R
        return BuddyKit.trianglePath(CGPoint(x: -R * earW * 0.45, y: R * 0.12), CGPoint(x: R * earW * 0.45, y: R * 0.12), CGPoint(x: sd * R * earL * 0.6, y: -R * 0.06), round: R * 0.03)
    }

    /// The helmet's placement: it drifts against the gaze and tips on a flex.
    private func helmetTransform(_ f: BuddyFrame) -> CGAffineTransform {
        CGAffineTransform(translationX: -sin(f.yaw) * f.R * 0.06, y: 0).rotated(by: helmetTip(f))
    }

    /// The horns, the cap and the rim band, on the head: the cap and rim are the head's own outline cut to a band.
    private func helmetPaths(_ f: BuddyFrame) -> (horns: [Path], cap: Path, rim: Path) {
        let R = f.R, ry = f.ry, T = helmetTransform(f)
        let horns = [-1.0, 1.0].map { (sd: CGFloat) -> Path in
            let x0 = sd * R * 0.60, y0 = -ry * 0.50, x1 = sd * R * 0.98, y1 = -ry * (1.0 + hornL * 0.8), cx = sd * R * 1.08, cy = -ry * 0.92
            var p = Path()
            p.move(to: CGPoint(x: x0, y: y0 + R * hornW))
            p.addQuadCurve(to: CGPoint(x: x1, y: y1), control: CGPoint(x: cx, y: cy + R * hornW * 0.5))
            p.addQuadCurve(to: CGPoint(x: x0, y: y0 - R * hornW), control: CGPoint(x: cx, y: cy - R * hornW * 0.9))
            p.closeSubpath()
            return p.applying(T)
        }
        let cap = f.path.intersection(Path(CGRect(x: -R * 2, y: -ry * 2, width: R * 4, height: ry * 2 - ry * capY))).applying(T)
        let band = f.path.intersection(Path(CGRect(x: -R * 2, y: -ry * capY - R * rim, width: R * 4, height: R * rim))).applying(T)
        return (horns, cap, band)
    }

    private func helmetOn(_ f: BuddyFrame) -> Bool { f.memory.flags[Self.helmetOffFlag] == nil && f.morph < 0.99 }

    private func scowl(_ f: BuddyFrame) -> CGFloat {
        let down = Self.low.contains(f.state) || f.playing(.annoyed, .sad) != nil
        return f.memory.eased("scowl", down ? 1 : 0, rate: 0.2)
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        let scowl = f.memory["scowl"] ?? 0
        var s = earTransforms(f, scowl: scowl).reduce(f.path) { $0.union(earPath(f, $1.0).applying($1.1)) }
        if helmetOn(f) {
            let h = helmetPaths(f)
            s = h.horns.reduce(s.union(h.cap).union(h.rim)) { $0.union($1) }
        }
        return s
    }

    // MARK: Paint

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, rx = f.rx, ry = f.ry, keep = 1 - m
        let (_, skinBottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
        let shade = skinBottom.mix(.black, 0.18).color()
        let scowl = scowl(f), flexK = flexK(f)
        BuddyKit.corona(ctx, f)
        // ears, behind the body
        for (sd, t) in earTransforms(f, scowl: scowl) {
            var c = ctx
            c.concatenate(t)
            c.fill(earPath(f, sd), with: .color(skinBottom.color()))
            let inner = f.taskColor.map { $0.mix(.black, 0.3).color() } ?? shade
            c.fill(innerEarPath(f, sd), with: .color(inner))
        }
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: gain)
        let yo = sin(f.yaw) * rx * 0.5, fy = -ry * 0.02 + ry * 0.14 * m
        // the brow ridge: two strokes over the eyes that drop and knit with the scowl
        if keep > 0.02 {
            var c = ctx
            c.clip(to: f.path)
            c.opacity *= keep
            let brow = f.taskColor != nil ? Color.black.opacity(0.28) : f.palette["brow"].color()
            let by = -ry * browY + fy + scowl * R * 0.08
            for sd: CGFloat in [-1, 1] {
                var b = c
                b.concatenate(CGAffineTransform(translationX: yo * 0.6 + sd * R * 0.24, y: by).rotated(by: sd * scowl * 0.22))
                b.fill(BuddyKit.roundedRect(-R * 0.23, -R * browH / 2, R * 0.46, R * browH, R * browH * 0.45), with: .color(brow))
            }
        }
        let ink = f.palette["ink"].color()
        BuddyKit.bodyEyes(ctx, f, Face(cy: fy, tx: rx, ty: ry, ink: ink))
        // two tusks, up from the lower lip
        if keep > 0.02 {
            var c = ctx
            c.opacity *= keep
            let ty = ry * 0.86 - sin(f.pitch) * ry * 0.2
            let tusk = f.taskColor.map { $0.mix(.white, 0.7).color() } ?? f.palette["tusk"].color()
            for sd: CGFloat in [-1, 1] {
                let tx = sd * R * tuskX + yo * 0.7
                BuddyKit.triangle(c, CGPoint(x: tx - R * tuskW, y: ty), CGPoint(x: tx + R * tuskW, y: ty), CGPoint(x: tx + sd * R * 0.02, y: ty - R * tuskH), round: R * 0.03, fill: tusk)
            }
        }
        BuddyKit.cheeks(ctx, f, cy: ry * 0.24, floor: blush, spread: 0.6)
        // fists, up beside the head while flexing
        if flexK > 0.01 {
            for sd: CGFloat in [-1, 1] {
                var c = ctx
                c.concatenate(CGAffineTransform(translationX: sd * rx * 1.05, y: ry * 0.4 - flexK * ry * 0.75).rotated(by: sd * 0.25))
                c.opacity *= min(1, flexK * 2)
                c.fill(BuddyKit.roundedRect(-R * 0.13, -R * 0.13, R * 0.26, R * 0.26, R * 0.07), with: .color(skinBottom.color()))
                var knuckles = Path()
                for k: CGFloat in [-1, 0, 1] {
                    knuckles.move(to: CGPoint(x: k * R * 0.07, y: -R * 0.11))
                    knuckles.addLine(to: CGPoint(x: k * R * 0.07, y: -R * 0.04))
                }
                c.stroke(knuckles, with: .color(shade), style: StrokeStyle(lineWidth: R * 0.03, lineCap: .round))
            }
        }
        // the helmet: horns, cap, rim; off while the greeting drops it in
        if helmetOn(f) && keep > 0.02 {
            let iron = f.palette["iron"], dark = f.palette["ironDark"], horn = f.palette["horn"]
            var c = ctx
            c.opacity *= keep
            let h = helmetPaths(f), T = helmetTransform(f)   // the shading follows the helmet's own tilt, as the study's does
            let hornShading = BuddyKit.linear([(0, horn.color()), (1, horn.mix(.black, 0.3).color())], CGPoint(x: 0, y: -ry * 1.3).applying(T), CGPoint(x: 0, y: -ry * 0.5).applying(T))
            for p in h.horns { c.fill(p, with: hornShading) }
            c.fill(h.cap, with: BuddyKit.linear([(0, iron.mix(.white, 0.18).color()), (1, iron.color())], CGPoint(x: 0, y: -ry).applying(T), CGPoint(x: 0, y: -ry * capY).applying(T)))
            c.fill(h.rim, with: .color(dark.color()))
        }
    }
}
