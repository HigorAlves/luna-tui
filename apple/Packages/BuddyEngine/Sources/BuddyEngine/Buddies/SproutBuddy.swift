import SwiftUI
import LunaDesign

/// Sprout, a cactus in a pot. It flowers when a task finishes, for love and
/// pride; its arms droop when things go wrong. Reference: `cactus` in buddies.js.
struct SproutBuddy: BuddyDesign {
    let id = BuddyID.sprout
    let themeSeed = ThemeSeed(key: "bottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Cactus light", hex: "#9BE08F"),
        PaletteEntry(key: "bottom", label: "Cactus shade", hex: "#3F9C59"),
        PaletteEntry(key: "potTop", label: "Pot light", hex: "#DE8A62"),
        PaletteEntry(key: "potBottom", label: "Pot shade", hex: "#A9552F"),
        PaletteEntry(key: "flower", label: "Flower", hex: "#FF8FB1"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#12301C"),
    ]
    let eyes = EyeMetrics(width: 0.22, height: 0.26, spacing: 0.34, pitch: 0)
    var fit: CGFloat { 1.05 }
    var centerOffsetY: CGFloat { -0.14 }
    var signatureEmotes: [BotEmote] { [.bloom, .grow] }

    private let armW: CGFloat = 0.26, armOut: CGFloat = 0.26, armLen: CGFloat = 0.42, potW: CGFloat = 0.80, potH: CGFloat = 0.44
    private let gain: CGFloat = 0.35, blush: CGFloat = 0.18
    private static let low: Set<BotState> = [.error, .ratelimit, .sleeping, .dizzy]

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: 0.66, hh: 0.90, degree: 3.2)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        func k(_ t: CGFloat, _ ms: CGFloat, _ e: @escaping (CGFloat) -> CGFloat) -> TweenKey { TweenKey(target: t, duration: ms, ease: e) }
        switch emote {
        case .bloom:
            return EmoteTake(eye: .some(.happy), duration: 2.2) { b, _ in
                b.emitAt(.petal, count: 6, x: 0, y: -1.15, vx: 0, vy: -0.15, life: 1.7, spread: 1.2, grav: 0.2)
            }
        case .grow:
            return EmoteTake(eye: .some(.wide), duration: 1.9) { b, _ in
                b.anim(.sy, keys: [k(1.24, 400, Ease.back), k(1.24, 800, Ease.lin), k(1, 500, Ease.inOut)])
                b.anim(.sx, keys: [k(0.92, 400, Ease.back), k(0.92, 800, Ease.lin), k(1, 500, Ease.inOut)])
                b.anim(.oy, keys: [k(-0.14, 400, Ease.out), k(-0.14, 800, Ease.lin), k(0, 500, Ease.inOut)])
            }
        default:
            return nil
        }
    }

    /// Left arm low, right arm high — and the right one waves; both droop when things go wrong.
    private func arms(_ f: BuddyFrame, droop: CGFloat) -> Path {
        let R = f.R, a = 1 - f.morph
        var p = Path()
        for (sd, y0, len) in [(-1.0, R * 0.14, R * armLen * 0.82), (1.0, -R * 0.10, R * armLen)] as [(CGFloat, CGFloat, CGFloat)] {
            let th = droop * 2.5 + (sd > 0 ? BuddyKit.wag(f.wave, 0.5) : 0)
            let ex = sd * (f.rx + R * armOut * a)
            p.move(to: CGPoint(x: sd * f.rx * 0.5, y: y0))
            p.addLine(to: CGPoint(x: ex, y: y0))
            p.addLine(to: CGPoint(x: ex + sin(th) * sd * len * a, y: y0 - cos(th) * len * a))
        }
        return p
    }

    private func pot(_ f: BuddyFrame) -> (body: Path, rim: Path, shine: Path, from: CGPoint, to: CGPoint) {
        let R = f.R, tw = R * potW, bw = tw * 0.74, y0 = f.ry * 0.58, y1 = f.ry + R * potH, dy = f.morph * R * 0.3
        let body = BuddyKit.polygon([CGPoint(x: -tw + R * 0.06, y: y0 + R * 0.10), CGPoint(x: tw - R * 0.06, y: y0 + R * 0.10),
                                         CGPoint(x: bw, y: y1 - R * 0.04), CGPoint(x: -bw, y: y1 - R * 0.04)])
        let rounded = body.union(body.strokedPath(StrokeStyle(lineWidth: R * 0.08, lineJoin: .round)))
        let t = CGAffineTransform(translationX: 0, y: dy)
        return (rounded.applying(t), BuddyKit.roundedRect(-tw * 1.08, y0, tw * 2.16, R * 0.17, R * 0.07).applying(t),
                BuddyKit.roundedRect(-tw * 1.08, y0, tw * 2.16, R * 0.06, R * 0.03).applying(t),
                CGPoint(x: tw, y: y0 + dy), CGPoint(x: -tw, y: y1 + dy))
    }

    private func flower(_ f: BuddyFrame, bloom: CGFloat) -> (petals: Path, middle: Path)? {
        let R = f.R, a = 1 - f.morph
        guard bloom > 0.02, a > 0.02 else { return nil }
        let t = CGAffineTransform(translationX: 0, y: -f.ry - R * 0.01).scaledBy(x: bloom * a, y: bloom * a)
        var petals = Path()
        for i in 0..<5 {
            let an = CGFloat(i) / 5 * .pi * 2 - .pi / 2
            petals.addPath(BuddyKit.circle(cos(an) * R * 0.12, sin(an) * R * 0.12, R * 0.10))
        }
        return (petals.applying(t), BuddyKit.circle(0, 0, R * 0.075).applying(t))
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        var s = f.path
        if f.morph < 0.98 {
            s = s.union(arms(f, droop: f.memory["droop"] ?? 0).strokedPath(StrokeStyle(lineWidth: f.R * armW * (1 - f.morph), lineCap: .round, lineJoin: .round)))
            let p = pot(f)
            s = s.union(p.body).union(p.rim)
        }
        if let fl = flower(f, bloom: f.memory["bloomShown"] ?? 0) { s = s.union(fl.petals) }
        return s
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, a = 1 - m, ry = f.ry
        let (top, bottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
        let droop = f.memory.eased("droop", Self.low.contains(f.state) || f.playing(.sad, .yawn) != nil ? 1 : 0, rate: 0.1)
        let opens = f.state == .finished || f.blush > 0.3 || f.playing(.bloom, .love, .proud, .grow) != nil
        let bloom = f.memory.eased("bloom", opens ? 1 : 0, rate: 0.12) * (f.playing(.bloom).map { 1 + 0.35 * BuddyKit.env($0.p) } ?? 1)
        f.memory["bloomShown"] = bloom
        BuddyKit.corona(ctx, f)
        if a > 0.02 {
            ctx.stroke(arms(f, droop: droop), with: .color(top.mix(bottom, 0.6).color()),
                       style: StrokeStyle(lineWidth: R * armW * a, lineCap: .round, lineJoin: .round))
        }
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: gain)
        // ribs
        var ribs = ctx
        ribs.clip(to: f.path)
        ribs.opacity *= a
        let yo = sin(f.yaw) * f.rx * 0.4
        for k: CGFloat in [-1, 1] {
            var arc = Path()
            arc.addArc(center: .zero, radius: 1, startAngle: .radians(k > 0 ? -.pi * 0.42 : .pi * 0.58), endAngle: .radians(k > 0 ? .pi * 0.42 : .pi * 1.42), clockwise: false)
            ribs.stroke(arc.applying(CGAffineTransform(translationX: yo, y: 0).scaledBy(x: f.rx * 0.42, y: ry * 1.05)),
                        with: .color(f.taskColor != nil ? Color.black.opacity(0.08) : Color(.sRGB, red: 10 / 255, green: 70 / 255, blue: 30 / 255, opacity: 0.20)),
                        lineWidth: max(0.6, R * 0.03))
        }
        BuddyKit.cheeks(ctx, f, cy: ry * 0.06, floor: blush, spread: 0.6)
        BuddyKit.bodyEyes(ctx, f, Face(cy: -ry * 0.14 + ry * 0.3 * m, tx: f.rx * 0.86, ty: ry * 0.5, ink: f.palette["ink"].color()))
        if let fl = flower(f, bloom: bloom) {
            ctx.fill(fl.petals, with: .color(f.palette["flower"].color()))
            ctx.fill(fl.middle, with: .color(Color(hex: "#FFD75E")))
        }
        if a > 0.02 {
            // The pot stands in front, hiding the foot of the cactus.
            let p = pot(f)
            var c = ctx
            c.opacity *= a
            let shading = BuddyKit.linear([(0, f.palette["potTop"].color()), (1, f.palette["potBottom"].color())], p.from, p.to)
            c.fill(p.body, with: shading)
            c.fill(p.rim, with: shading)
            c.fill(p.shine, with: .color(Color.white.opacity(0.16)))
        }
    }
}
