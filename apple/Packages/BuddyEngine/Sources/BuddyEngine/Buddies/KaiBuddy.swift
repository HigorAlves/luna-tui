import SwiftUI
import LunaDesign

/// Kai, a guy in a big wig and round glasses. The wig slips crooked when
/// something goes wrong; the glasses turn with the gaze. Reference: `kai` in
/// buddies.js.
public struct KaiBuddy: BuddyDesign, Sendable {
    let id = BuddyID.kai
    let themeSeed = ThemeSeed(key: "bottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Skin light", hex: "#F3CDA6"),
        PaletteEntry(key: "bottom", label: "Skin shade", hex: "#D29C74"),
        PaletteEntry(key: "hair", label: "Wig", hex: "#2A1C15"),
        PaletteEntry(key: "frameColor", label: "Glasses", hex: "#17171B"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#1E1410"),
    ]
    let eyes = EyeMetrics(width: 0.19, height: 0.23, spacing: 0.37, pitch: 0.04)
    var fit: CGFloat { 0.84 }
    var centerOffsetY: CGFloat { 0.14 }
    var signatureEmotes: [BotEmote] { [.glasses, .wigflip] }

    private let hw: CGFloat = 0.92, hh: CGFloat = 0.98, degree: CGFloat = 2.4
    private let wigW: CGFloat = 1.16, wigH: CGFloat = 1.08, wigY: CGFloat = 0.22, curl: CGFloat = 0.6, curls: CGFloat = 13
    private let fringe: CGFloat = 0.30, side: CGFloat = 0.22, slip: CGFloat = 0.22
    private let lens: CGFloat = 0.21, frame: CGFloat = 0.04, smile: CGFloat = 0.5, blush: CGFloat = 0.16, gain: CGFloat = 0.4
    private static let low: Set<BotState> = [.error, .ratelimit, .sleeping, .dizzy]

    /// A scene can take the wig off and fly it around as a prop.
    public static let wigOffFlag = "wigOff"

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: hw, hh: hh, degree: degree)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .glasses:
            return EmoteTake(eye: .some(.pill), duration: 1.5) { b, _ in
                b.anim(.pitch, keys: [TweenKey(target: 0.12, duration: 250, ease: Ease.out), TweenKey(target: 0, duration: 500, ease: Ease.inOut)])
            }
        case .wigflip:
            return EmoteTake(eye: .some(.dot), duration: 2.1) { b, _ in
                b.anim(.es, keys: [TweenKey(target: 1.25, duration: 200, ease: Ease.out), TweenKey(target: 1.25, duration: 1100, ease: Ease.lin),
                                   TweenKey(target: 1, duration: 300, ease: Ease.out)])
                b.emitAt(.bang, count: 1, x: 0.75, y: -0.6, vx: 0.05, vy: -0.2, life: 0.9)
            }
        default:
            return nil
        }
    }

    /// The wig's curls sway round its rim, barely.
    func restRate(R: CGFloat, tint: CGFloat) -> Double {
        BuddyKit.restRate(speed: 0.04 * 1.3 * 3 / curls * wigW, R: R)
    }

    /// The wig's outline: a lobed ellipse above the head, curls along its rim.
    private func wigPath(_ f: BuddyFrame) -> Path {
        let R = f.R, cy = -f.ry * wigY, ax = R * wigW, ay = R * wigH * 0.82, n = curls.rounded()
        let sway = BuddyKit.wag(f.wave, 0.5) + sin(f.time * 1.3) * 0.04
        return BuddyKit.polygon((0...96).map { i in
            let a = CGFloat(i) / 96 * .pi * 2, lobe = 1 + curl * 0.075 * cos(n * a + sway * 3)
            return CGPoint(x: cos(a) * ax * lobe, y: cy + sin(a) * ay * lobe)
        })
    }

    /// Where the wig sits: drifting against the gaze, askew when things go wrong, flying on a flip.
    private func wigPlacement(_ f: BuddyFrame) -> CGAffineTransform {
        let R = f.R, keep = 1 - f.morph
        let askew = (f.memory["askew"] ?? 0) * slip
        let drift = -sin(f.yaw) * R * 0.06
        var lift: CGFloat = 0, spin: CGFloat = 0
        if let wf = f.playing(.wigflip) {
            lift = wf.p < 0.3 ? Ease.out(wf.p / 0.3) : wf.p < 0.62 ? 1 : 1 - Ease.back(BuddyKit.clamp((wf.p - 0.62) / 0.3, 0, 1))
            spin = Ease.inOut(BuddyKit.clamp((wf.p - 0.1) / 0.55, 0, 1)) * .pi * 2
        }
        return CGAffineTransform(translationX: drift + askew * R * 0.35, y: -askew * R * 0.06 - lift * R * 0.75)
            .rotated(by: askew * 0.55 + sin(spin) * 0.5).scaledBy(x: keep, y: keep)
    }

    private func ears(_ f: BuddyFrame) -> [Path] {
        let R = f.R, hs = BuddyKit.hardware(R: R, morph: f.morph)
        guard hs > 0.01 else { return [] }
        let fy = f.ry * 0.06 + f.ry * 0.08 * f.morph, drift = -sin(f.yaw) * R * 0.06
        return [-1.0, 1.0].map { (sd: CGFloat) in BuddyKit.ellipse(sd * f.rx * 0.97 + drift * 0.3, fy + R * 0.04, R * 0.12, R * 0.16) }
    }

    private var wigOn: (BuddyFrame) -> Bool { { $0.memory.flags[Self.wigOffFlag] == nil && $0.morph < 0.99 } }

    func silhouette(_ f: BuddyFrame) -> Path {
        var s = ears(f).reduce(f.path) { $0.union($1) }
        if wigOn(f) {
            let back = wigPath(f).intersection(Path(CGRect(x: -f.R * 3, y: -f.R * 3, width: f.R * 6, height: f.R * 3 + f.ry * side)))
            s = s.union(back.applying(wigPlacement(f)))
        }
        return s
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, rx = f.rx, ry = f.ry, keep = 1 - m
        let (skinTop, skinBottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
        let hair = f.palette["hair"]
        let fy = ry * 0.06 + ry * 0.08 * m
        // The wig slips sideways and tilts when something goes wrong, or on a slap.
        _ = f.memory.eased("askew", Self.low.contains(f.state) ? 1 : 0, rate: 0.08)
        BuddyKit.corona(ctx, f)
        let wig = wigPath(f), place = wigPlacement(f)
        let wigShading = BuddyKit.linear([(0, hair.mix(.white, 0.16).color()), (1, hair.mix(.black, 0.25).color())],
                                             CGPoint(x: 0, y: -ry * 1.2), CGPoint(x: 0, y: ry * 0.4))
        // back of the wig, behind the head, down to the side length
        if keep > 0.01 && wigOn(f) {
            var c = ctx
            c.concatenate(place)
            c.clip(to: Path(CGRect(x: -R * 3, y: -R * 3, width: R * 6, height: R * 3 + ry * side)))
            c.fill(wig, with: wigShading)
        }
        // ears, at eye height
        var earCtx = ctx
        earCtx.opacity *= BuddyKit.clamp(BuddyKit.hardware(R: R, morph: m) * 1.6, 0, 1)
        for e in ears(f) { earCtx.fill(e, with: .color(skinTop.mix(skinBottom, 0.6).color())) }

        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: gain)
        BuddyKit.cheeks(ctx, f, cy: fy + ry * 0.26, floor: blush, spread: 0.58)
        let ink = f.palette["ink"].color()
        let face = Face(cy: fy, tx: rx * 0.92, ty: ry, ink: ink)
        BuddyKit.bodyEyes(ctx, f, face)

        // nose and mouth ride with the gaze
        if keep > 0.02 && R > 8 {
            let nx = sin(f.yaw) * rx * 0.6, ny = fy + R * 0.2 - sin(f.pitch) * ry * 0.3
            var c = ctx
            c.clip(to: f.path)
            c.opacity *= keep
            var nose = Path()
            nose.addArc(center: CGPoint(x: nx, y: ny), radius: R * 0.045, startAngle: .radians(.pi * 0.15), endAngle: .radians(.pi * 0.85), clockwise: false)
            c.stroke(nose, with: .color(skinBottom.mix(.black, 0.25).color(0.8)), style: StrokeStyle(lineWidth: max(0.6, R * 0.03), lineCap: .round))
            let kind = BuddyKit.mouth(f)
            if kind == .smile {
                var mouth = Path()
                mouth.move(to: CGPoint(x: nx - R * 0.13, y: ny + R * 0.15))
                mouth.addQuadCurve(to: CGPoint(x: nx + R * 0.13, y: ny + R * 0.15), control: CGPoint(x: nx, y: ny + R * 0.15 + R * 0.09 * smile * 2))
                c.stroke(mouth, with: .color(ink), style: StrokeStyle(lineWidth: max(0.7, R * 0.035), lineCap: .round))
            } else {
                BuddyKit.drawMouth(c, x: nx, y: ny + R * 0.15, w: R * 0.13, R: R, kind, ink: ink, p: f.emote?.p ?? 0)
            }
        }

        // round glasses over the eyes: lenses, bridge, arms to the ears
        if keep > 0.02 && R > 6 {
            let fc = f.palette["frameColor"].color(), lr = R * lens, lw = max(0.7, R * frame)
            // fix glasses: pushed up the nose, then a glint runs across the lenses
            let fg = f.playing(.glasses)
            let push = fg.map { -R * 0.1 * BuddyKit.env($0.p, 0.2, 0.45) } ?? 0
            let glint = fg.map { BuddyKit.smooth(0.45, 0.85, $0.p) } ?? -1
            var g = ctx
            g.opacity *= keep
            let style = StrokeStyle(lineWidth: lw, lineCap: .round)
            var lenses: [(sd: CGFloat, x: CGFloat, y: CGFloat, fx: CGFloat)] = []
            for sd: CGFloat in [-1, 1] {
                let yaw = sd * eyes.spacing + f.yaw, pitch = eyes.pitch + f.pitch, cp = cos(pitch)
                guard cos(yaw) * cp > 0.04 else { continue }
                lenses.append((sd, sin(yaw) * cp * face.tx, face.cy - sin(pitch) * face.ty + push, max(0.2, cos(yaw))))
            }
            for q in lenses {
                var l = g
                l.translateBy(x: q.x, y: q.y); l.scaleBy(x: q.fx, y: 1)
                let ring = BuddyKit.circle(0, 0, lr)
                l.fill(ring, with: .color(Color(.sRGB, red: 200 / 255, green: 225 / 255, blue: 1, opacity: 0.14)))
                if R > 14 {
                    var hl = Path(); hl.addArc(center: .zero, radius: lr * 0.68, startAngle: .radians(-.pi * 0.42), endAngle: .radians(-.pi * 0.12), clockwise: false)
                    l.stroke(hl, with: .color(Color.white.opacity(0.55)), lineWidth: max(0.6, lw * 0.6))
                }
                l.stroke(ring, with: .color(fc), style: style)
                if glint > 0 && glint < 1 {
                    var gl = l
                    gl.clip(to: BuddyKit.circle(0, 0, lr * 0.92))
                    let gx = BuddyKit.lerp(-lr * 1.6, lr * 1.6, glint)
                    var line = Path(); line.move(to: CGPoint(x: gx - lr, y: lr)); line.addLine(to: CGPoint(x: gx + lr, y: -lr))
                    gl.stroke(line, with: .color(Color.white.opacity(0.85)), lineWidth: lr * 0.35)
                }
                // the arm, from the lens's outer edge back towards the ear
                let ox = q.x + q.sd * lr * q.fx, ex = q.sd * rx * 0.96
                if q.sd * (ex - ox) > 0 {
                    var arm = Path(); arm.move(to: CGPoint(x: ox, y: q.y - lr * 0.15)); arm.addLine(to: CGPoint(x: ex, y: q.y - lr * 0.35))
                    g.stroke(arm, with: .color(fc), style: style)
                }
            }
            if lenses.count == 2 {
                let L = lenses[0], Rt = lenses[1], a = L.x + lr * L.fx, b = Rt.x - lr * Rt.fx
                var bridge = Path()
                bridge.move(to: CGPoint(x: a, y: L.y - lr * 0.15))
                bridge.addQuadCurve(to: CGPoint(x: b, y: Rt.y - lr * 0.15), control: CGPoint(x: (a + b) / 2, y: (L.y + Rt.y) / 2 - lr * 0.55))
                g.stroke(bridge, with: .color(fc), style: style)
            }
        }

        // front of the wig: everything above a scalloped fringe line, with sideburns past the temples
        if keep > 0.01 && wigOn(f) {
            var c = ctx
            c.concatenate(place)
            let n = (curls * 0.7).rounded()
            var fringeLine = Path()
            fringeLine.move(to: CGPoint(x: -R * 3, y: -R * 3)); fringeLine.addLine(to: CGPoint(x: R * 3, y: -R * 3)); fringeLine.addLine(to: CGPoint(x: R * 3, y: ry * side))
            for i in 0...48 {
                let u = 1 - CGFloat(i) / 48 * 2, au = abs(u)
                let base = -ry * fringe * (1 - BuddyKit.smooth(0.62, 0.9, au)) + ry * side * BuddyKit.smooth(0.78, 1, au)
                let sc = curl * R * 0.085 * abs(sin(u * n * .pi / 2 + 0.5))
                fringeLine.addLine(to: CGPoint(x: u * rx * 1.3, y: base + sc))
            }
            fringeLine.addLine(to: CGPoint(x: -R * 3, y: ry * side)); fringeLine.closeSubpath()
            c.clip(to: fringeLine)
            c.fill(wig, with: wigShading)
            if R > 12 {
                var sheen = Path()
                sheen.addArc(center: .zero, radius: 1, startAngle: .radians(-.pi * 0.78), endAngle: .radians(-.pi * 0.45), clockwise: false)
                c.stroke(sheen.applying(CGAffineTransform(translationX: 0, y: -ry * wigY).scaledBy(x: R * wigW * 0.62, y: R * wigH * 0.6)),
                         with: .color(Color.white.opacity(0.09 * keep)), style: StrokeStyle(lineWidth: R * 0.12, lineCap: .round))
            }
        }
    }
}
