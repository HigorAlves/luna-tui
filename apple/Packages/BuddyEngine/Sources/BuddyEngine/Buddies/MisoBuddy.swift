import SwiftUI
import LunaDesign

/// Miso, a cat: Luna's kind of head with two ears, tabby stripes, whiskers and
/// a nose. The ears flick to wave, prick up when surprised and go flat when
/// something is wrong. Reference: `cat` in buddies.js.
struct MisoBuddy: BuddyDesign {
    let id = BuddyID.miso
    let themeSeed = ThemeSeed(key: "bottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Fur light", hex: "#FFD3A0"),
        PaletteEntry(key: "bottom", label: "Fur shade", hex: "#F29C4E"),
        PaletteEntry(key: "inner", label: "Inner ear", hex: "#FFB3C1"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#2A1B12"),
    ]
    let eyes = EyeMetrics(width: 0.25, height: 0.30, spacing: 0.35, pitch: 0)
    var fit: CGFloat { 0.86 }
    var centerOffsetY: CGFloat { 0.12 }
    var signatureEmotes: [BotEmote] { [.purr, .hiss] }

    private let earH: CGFloat = 0.48, earW: CGFloat = 0.27, earX: CGFloat = 0.60, gain: CGFloat = 0.45, blush: CGFloat = 0.15

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: 1.04, hh: 0.86, degree: 2.8)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        func k(_ t: CGFloat, _ ms: CGFloat, _ e: @escaping (CGFloat) -> CGFloat = Ease.out) -> TweenKey { TweenKey(target: t, duration: ms, ease: e) }
        switch emote {
        case .purr:
            return EmoteTake(eye: .some(.closed), duration: 2.2) { b, d in
                var jitter = (0..<40).map { k($0 % 2 == 1 ? 0.012 : -0.012, 40, Ease.lin) }
                jitter.append(k(0, 60))
                b.anim(.ox, keys: jitter)
                b.anim(.blush, keys: [k(0.7, 300), k(0.7, CGFloat(d * 1000 - 800), Ease.lin), k(0, 400, Ease.inOut)])
                b.emitAt(.txt, count: 2, x: 0.6, y: -0.55, vx: 0.25, vy: -0.2, life: 1.1, spread: 0.3, text: "prr")
            }
        case .hiss:
            return EmoteTake(eye: .some(.line), duration: 1.5) { b, _ in
                b.anim(.sx, keys: [k(1.14, 120), k(1.14, 800, Ease.lin), k(1, 400, Ease.inOut)])
                b.anim(.sy, keys: [k(0.9, 120), k(0.9, 800, Ease.lin), k(1, 400, Ease.inOut)])
                b.anim(.ox, keys: [k(0.03, 40, Ease.lin), k(-0.03, 40, Ease.lin), k(0.02, 40, Ease.lin), k(0, 60)])
                b.emitAt(.txt, count: 1, x: 0.7, y: -0.7, vx: 0.3, vy: -0.1, life: 0.9, text: "hss")
            }
        default:
            return nil
        }
    }

    private static let low: Set<BotState> = [.error, .ratelimit, .sleeping, .dizzy]

    /// Each ear's placement: flat when things go wrong, pricked when surprised, flicking on a wave.
    private func earTransforms(_ f: BuddyFrame, flat: CGFloat) -> [(CGFloat, CGAffineTransform)] {
        let perk = f.playing(.surprised, .confused), earK = 1 + 0.28 * (perk.map { BuddyKit.env($0.p, 0.1, 0.7) } ?? 0)
        return [-1.0, 1.0].map { (sd: CGFloat) in
            (sd, CGAffineTransform(translationX: sd * f.rx * earX, y: -f.ry * 0.74)
                .rotated(by: sd * flat * 0.75 + (sd > 0 ? BuddyKit.wag(f.wave, 0.35) : 0) + f.yaw * 0.12)
                .scaledBy(x: 1 - f.morph, y: (1 - f.morph) * earK))
        }
    }

    private func flat(_ f: BuddyFrame) -> CGFloat {
        let down = Self.low.contains(f.state) || f.playing(.annoyed, .sad, .hiss) != nil
        return f.memory.eased("flat", down ? 1 : 0, rate: 0.25)
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        let R = f.R, flat = f.memory["flat"] ?? 0
        return earTransforms(f, flat: flat).reduce(f.path) { s, e in
            s.union(BuddyKit.trianglePath(CGPoint(x: -R * earW, y: R * 0.2), CGPoint(x: R * earW, y: R * 0.2), CGPoint(x: e.0 * R * 0.10, y: -R * earH), round: R * 0.07).applying(e.1))
        }
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, hs = BuddyKit.hardware(R: R, morph: m)
        let (top, bottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
        let fur = top.mix(bottom, 0.55).color()
        let inner = f.taskColor.map { $0.mix(RGB(1, 150 / 255, 170 / 255), 0.5).color() } ?? f.palette["inner"].color()
        BuddyKit.corona(ctx, f)
        // Ears carry the silhouette, so they survive at every size and only fold into the mailbox.
        for (sd, t) in earTransforms(f, flat: flat(f)) {
            var c = ctx
            c.concatenate(t)
            BuddyKit.triangle(c, CGPoint(x: -R * earW, y: R * 0.2), CGPoint(x: R * earW, y: R * 0.2), CGPoint(x: sd * R * 0.10, y: -R * earH), round: R * 0.07, fill: fur)
            BuddyKit.triangle(c, CGPoint(x: -R * earW * 0.5, y: R * 0.16), CGPoint(x: R * earW * 0.5, y: R * 0.16), CGPoint(x: sd * R * 0.08, y: -R * earH * 0.58), round: R * 0.03, fill: inner)
        }
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: gain)
        let yo = sin(f.yaw) * f.rx * 0.5, fy = -f.ry * 0.02 + f.ry * 0.14 * m
        // tabby stripes on the forehead
        var stripes = ctx
        stripes.clip(to: f.path)
        stripes.opacity *= 1 - m
        let stripe = f.taskColor != nil ? Color.black.opacity(0.09) : Color(.sRGB, red: 170 / 255, green: 84 / 255, blue: 20 / 255, opacity: 0.34)
        for k: CGFloat in [-1, 0, 1] {
            let h = R * (k != 0 ? 0.22 : 0.30)
            stripes.fill(BuddyKit.roundedRect(k * R * 0.17 + yo - R * 0.04, -f.ry - R * 0.05, R * 0.08, h + R * 0.05, R * 0.04), with: .color(stripe))
        }
        BuddyKit.cheeks(ctx, f, cy: f.ry * 0.24, floor: blush, spread: 0.6)
        let ink = f.palette["ink"].color()
        BuddyKit.bodyEyes(ctx, f, Face(cy: fy, tx: f.rx, ty: f.ry, ink: ink))
        // nose, mouth and whiskers ride with the gaze
        let nx = sin(f.yaw) * f.rx * 0.62, ny = fy + R * 0.21 - sin(f.pitch) * f.ry * 0.3, a = 1 - m
        if a > 0.02 {
            var c = ctx
            c.opacity *= a
            c.clip(to: f.path)
            BuddyKit.triangle(c, CGPoint(x: nx - R * 0.055, y: ny - R * 0.03), CGPoint(x: nx + R * 0.055, y: ny - R * 0.03), CGPoint(x: nx, y: ny + R * 0.04), round: R * 0.025, fill: Color(hex: "#F07A8C"))
            if R > 12 {
                var mouth = c
                mouth.opacity *= 0.7
                var l = Path(); l.addArc(center: CGPoint(x: nx - R * 0.07, y: ny + R * 0.07), radius: R * 0.07, startAngle: .zero, endAngle: .radians(.pi * 0.9), clockwise: false)
                var r = Path(); r.addArc(center: CGPoint(x: nx + R * 0.07, y: ny + R * 0.07), radius: R * 0.07, startAngle: .radians(.pi * 0.1), endAngle: .radians(.pi), clockwise: false)
                let st = StrokeStyle(lineWidth: R * 0.035, lineCap: .round)
                mouth.stroke(l, with: .color(ink), style: st); mouth.stroke(r, with: .color(ink), style: st)
            }
        }
        if hs > 0.01 {
            var c = ctx
            c.opacity *= hs * 0.34
            var w = Path()
            for sd: CGFloat in [-1, 1] { for k: CGFloat in [-1, 1] {
                w.move(to: CGPoint(x: nx + sd * f.rx * 0.58, y: ny + k * R * 0.05))
                w.addLine(to: CGPoint(x: nx + sd * (f.rx * 0.58 + R * 0.46), y: ny + k * R * 0.15))
            } }
            c.stroke(w, with: .color(ink), style: StrokeStyle(lineWidth: max(0.6, R * 0.022), lineCap: .round))
        }
    }
}
