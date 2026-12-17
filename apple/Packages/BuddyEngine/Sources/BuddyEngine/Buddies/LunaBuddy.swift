import SwiftUI
import LunaDesign

/// Luna, the moon. Maria and craters sit at their real near-side positions
/// and are projected onto a sphere that turns with the gaze, so the moon reads
/// as a ball. No phase shadow. Reference: `luna` in buddies.js.
struct LunaBuddy: BuddyDesign {
    let id = BuddyID.luna
    /// Periwinkle moonlight: the maria's own grey made a theme that looked switched off.
    let themeSeed = ThemeSeed(key: "mare", floor: 0.05, color: "#7C8CFF", whiteText: true)
    public let palette = [
        PaletteEntry(key: "top", label: "Lit top", hex: "#FBFAF6"),
        PaletteEntry(key: "bottom", label: "Lit bottom", hex: "#C3C1BC"),
        PaletteEntry(key: "mare", label: "Maria", hex: "#6F7480"),
        PaletteEntry(key: "ink", label: "Eyes", hex: "#241C16"),
    ]
    let eyes = EyeMetrics(width: 0.25, height: 0.28, spacing: 0.35, pitch: -0.06)
    var fit: CGFloat { 0.96 }
    var drawsHands: Bool { true }
    var signatureEmotes: [BotEmote] { [.spin, .shine] }

    // The surface, tuned in the study.
    private static let seas: CGFloat = 0.6, seaSize: CGFloat = 1.6, craterK: CGFloat = 0.85
    private static let rayK: CGFloat = 0.45, grainK: CGFloat = 0.35, spinK: CGFloat = 1, tinted: CGFloat = 0.45, blush: CGFloat = 0.2

    /// A sea blob or a crater, at a longitude/latitude in degrees; sizes are fractions of R.
    private struct Spot { let lon, lat, r, a: CGFloat; var bright: CGFloat = 0; var rays: CGFloat = 0; var floor: CGFloat = 0 }

    /// Maria: soft blobs, two or three per sea, which is what gives them ragged edges.
    private static let maria: [Spot] = [
        // Oceanus Procellarum
        .init(lon: -76, lat: 28, r: 0.15, a: 0.4), .init(lon: -66, lat: 14, r: 0.2, a: 0.45), .init(lon: -56, lat: 0, r: 0.2, a: 0.45),
        .init(lon: -60, lat: -12, r: 0.14, a: 0.4), .init(lon: -46, lat: 20, r: 0.18, a: 0.45), .init(lon: -40, lat: 4, r: 0.15, a: 0.4),
        .init(lon: -52, lat: 38, r: 0.12, a: 0.35),
        // Imbrium, Frigoris
        .init(lon: -16, lat: 35, r: 0.2, a: 0.55), .init(lon: -27, lat: 30, r: 0.15, a: 0.45), .init(lon: -4, lat: 41, r: 0.13, a: 0.45),
        .init(lon: -30, lat: 46, r: 0.1, a: 0.35), .init(lon: -30, lat: 57, r: 0.08, a: 0.35), .init(lon: -12, lat: 59, r: 0.08, a: 0.35),
        .init(lon: 8, lat: 58, r: 0.08, a: 0.32), .init(lon: 28, lat: 57, r: 0.07, a: 0.3),
        // Insularum, Cognitum, Vaporum
        .init(lon: -24, lat: 8, r: 0.11, a: 0.35), .init(lon: -23, lat: -10, r: 0.08, a: 0.35), .init(lon: 4, lat: 13, r: 0.07, a: 0.4),
        // Serenitatis → Tranquillitatis → Fecunditatis; Crisium
        .init(lon: 18, lat: 28, r: 0.14, a: 0.6), .init(lon: 11, lat: 21, r: 0.09, a: 0.45),
        .init(lon: 28, lat: 10, r: 0.14, a: 0.55), .init(lon: 22, lat: 3, r: 0.11, a: 0.45), .init(lon: 39, lat: 5, r: 0.1, a: 0.45),
        .init(lon: 50, lat: -5, r: 0.1, a: 0.45), .init(lon: 55, lat: -15, r: 0.07, a: 0.4), .init(lon: 59, lat: 17, r: 0.1, a: 0.7),
        // Nectaris, Nubium, Humorum
        .init(lon: 35, lat: -15, r: 0.07, a: 0.5), .init(lon: -15, lat: -20, r: 0.12, a: 0.4), .init(lon: -5, lat: -25, r: 0.08, a: 0.35),
        .init(lon: -38, lat: -24, r: 0.08, a: 0.5),
    ]
    private static let craters: [Spot] = [
        .init(lon: -11, lat: -43, r: 0.075, a: 0.9, bright: 1, rays: 1),     // Tycho
        .init(lon: -20, lat: 10, r: 0.06, a: 0.8, bright: 0.6, rays: 0.45),  // Copernicus
        .init(lon: -38, lat: 8, r: 0.035, a: 0.6, bright: 0.7),              // Kepler
        .init(lon: -47, lat: 24, r: 0.03, a: 0.4, bright: 1),                // Aristarchus
        .init(lon: -9, lat: 52, r: 0.05, a: 0.9, floor: 0.35),               // Plato
        .init(lon: 26, lat: -36, r: 0.07, a: 0.7), .init(lon: 46, lat: -40, r: 0.05, a: 0.7),
        .init(lon: 6, lat: -60, r: 0.06, a: 0.6), .init(lon: -30, lat: -55, r: 0.045, a: 0.6),
        .init(lon: 60, lat: -22, r: 0.04, a: 0.6), .init(lon: 3, lat: -8, r: 0.03, a: 0.5),
    ]

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: 1.0, hh: 0.98, degree: 2.0)
    }

    /// spin: the surface turns once under a face that stays put. shine: the disc lights up.
    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .spin:
            return EmoteTake(eye: .some(.happy), duration: 1.9) { b, _ in
                b.anim(.tilt, keys: [TweenKey(target: 0.08, duration: 450, ease: Ease.inOut), TweenKey(target: 0, duration: 900, ease: Ease.inOut)])
            }
        case .shine:
            return EmoteTake(eye: .some(.star), duration: 1.8) { b, _ in b.emitRing(.spark, count: 8, r: 1.25, speed: 0.3, life: 1) }
        default:
            return nil
        }
    }

    /// A surface point projected onto the disc: position, facing (0 at the limb) and radial angle.
    private struct Projected { let x, y, z, ang: CGFloat }

    private func project(_ lon: CGFloat, _ lat: CGFloat, _ f: BuddyFrame, spinX: CGFloat) -> Projected {
        let yaw = f.yaw * Self.spinK, pitch = f.pitch * Self.spinK
        let la = lat * .pi / 180, lo = lon * .pi / 180 + yaw + spinX
        let px = cos(la) * sin(lo), py = sin(la), pz = cos(la) * cos(lo)
        let cp = cos(pitch), sp = sin(pitch)
        let py2 = py * cp + pz * sp, pz2 = pz * cp - py * sp
        return Projected(x: px * f.rx, y: -py2 * f.ry, z: pz2, ang: atan2(-py2 * f.ry, px * f.rx))
    }

    /// A surface disc of radius r, foreshortened by its facing.
    private func spot(_ q: Projected, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: -max(r * q.z, 0.01), y: -r, width: max(r * q.z, 0.01) * 2, height: r * 2))
            .applying(CGAffineTransform(rotationAngle: q.ang).concatenating(CGAffineTransform(translationX: q.x, y: q.y)))
    }

    /// The study's seeded random, so the grain and rays land where they did there.
    private struct Seeded { var seed: Double; mutating func next() -> CGFloat { seed = (seed * 16807).truncatingRemainder(dividingBy: 2147483647); return CGFloat(seed / 2147483647) } }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph
        let spinX: CGFloat = f.playing(.spin).map { Ease.inOut(BuddyKit.clamp($0.p / 0.85, 0, 1)) * .pi * 2 } ?? 0
        BuddyKit.corona(ctx, f)
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: 1)

        let fade = BuddyKit.clamp(1 - m * 2, 0, 1) * (f.taskColor != nil ? Self.tinted : 1)
        if fade > 0.01 {
            var s = ctx
            s.clip(to: f.path)
            let mare = f.taskColor.map { $0.mix(.black, 0.45) } ?? f.palette["mare"]

            // Maria in one layer, so overlapping blobs merge into flat seas.
            var seas = s
            seas.opacity *= Self.seas * 0.6 * fade
            seas.drawLayer { layer in
                for b in Self.maria {
                    let q = project(b.lon, b.lat, f, spinX: spinX)
                    guard q.z > 0 else { continue }
                    let r = b.r * R * Self.seaSize, a = min(1, b.a * 1.6) * BuddyKit.smooth(0, 0.4, q.z)
                    var c = layer
                    c.translateBy(x: q.x, y: q.y); c.rotate(by: .radians(q.ang)); c.scaleBy(x: max(q.z, 0.05), y: 1)
                    c.fill(BuddyKit.circle(0, 0, r), with: BuddyKit.radial([(0, mare.color(a)), (0.5, mare.color(a)), (1, mare.color(0))], .zero, 0, r))
                }
            }

            // Regolith grain, only where there are pixels enough to carry it.
            if R >= 40 && f.taskColor == nil {
                var rnd = Seeded(seed: 7)
                for _ in 0..<160 {
                    let lon = rnd.next() * 180 - 90, lat = asin(rnd.next() * 2 - 1) * 180 / .pi
                    let dark = rnd.next() < 0.35, sz = 0.005 + rnd.next() * 0.009
                    let q = project(lon, lat, f, spinX: spinX)
                    guard q.z > 0.05 else { continue }
                    let col = dark ? Color(.sRGB, red: 70 / 255, green: 72 / 255, blue: 80 / 255, opacity: 0.12 * Self.grainK * fade * q.z)
                                   : Color.white.opacity(0.35 * Self.grainK * fade * q.z)
                    s.fill(spot(q, sz * R), with: .color(col))
                }
            }

            // Tycho's and Copernicus' ray systems.
            if R >= 24 && f.taskColor == nil {
                for c in Self.craters where c.rays > 0 {
                    var rnd = Seeded(seed: ((c.lon + 200) * 7 + c.lat * 3).rounded())
                    for _ in 0..<10 {
                        let dir = rnd.next() * .pi * 2, len = (0.2 + rnd.next() * 0.55) * c.rays
                        var prev: Projected? = nil
                        for k in 0...8 {
                            let d = len * CGFloat(k) / 8 * 57.3
                            let q = project(c.lon + cos(dir) * d / max(0.3, cos(c.lat * .pi / 180)), c.lat + sin(dir) * d, f, spinX: spinX)
                            if let p = prev, q.z > 0, p.z > 0 {
                                var line = Path(); line.move(to: CGPoint(x: p.x, y: p.y)); line.addLine(to: CGPoint(x: q.x, y: q.y))
                                s.stroke(line, with: .color(Color.white.opacity(0.2 * Self.rayK * fade * (1 - CGFloat(k) / 8) * q.z)),
                                         style: StrokeStyle(lineWidth: max(0.8, R * 0.045 * (1 - CGFloat(k) / 8 * 0.5)), lineCap: .round))
                            }
                            prev = q
                        }
                    }
                }
            }

            // Craters, lit from the upper right like the body: the far wall
            // catches the light, the near one is in shadow, the rim glints.
            for c in Self.craters {
                let q = project(c.lon, c.lat, f, spinX: spinX)
                guard q.z > 0.08 else { continue }
                let r = c.r * R * min(Self.craterK, 1.15)
                guard r * max(q.z, 0.3) >= (c.r < 0.05 ? 1.6 : 0.8) else { continue }
                let k = Self.craterK * fade * c.a * BuddyKit.smooth(0.08, 0.4, q.z)
                var cc = s
                cc.translateBy(x: q.x, y: q.y); cc.rotate(by: .radians(q.ang)); cc.scaleBy(x: q.z, y: 1); cc.rotate(by: .radians(-q.ang))
                let lx: CGFloat = 0.55, ly: CGFloat = -0.83
                if c.floor > 0 { cc.fill(BuddyKit.circle(0, 0, r * 0.85), with: .color(mare.color(c.floor * k))) }
                if c.bright > 0 {
                    cc.fill(BuddyKit.circle(0, 0, r * 1.8), with: BuddyKit.radial([(0, Color.white.opacity(0.55 * c.bright * k)), (1, Color.white.opacity(0))], .zero, 0, r * 1.8))
                }
                cc.fill(BuddyKit.circle(0, 0, r), with: BuddyKit.radial([
                    (0, Color(.sRGB, red: 78 / 255, green: 74 / 255, blue: 72 / 255, opacity: 0.55 * k)),
                    (0.7, Color(.sRGB, red: 96 / 255, green: 92 / 255, blue: 90 / 255, opacity: 0.25 * k)),
                    (1, Color(.sRGB, red: 96 / 255, green: 92 / 255, blue: 90 / 255, opacity: 0)),
                ], CGPoint(x: lx * r * 0.45, y: ly * r * 0.45), r * 0.1, r))
                let a0 = atan2(-ly, -lx)
                var rim = Path()
                rim.addArc(center: .zero, radius: r * 0.92, startAngle: .radians(a0 - 1.2), endAngle: .radians(a0 + 1.2), clockwise: false)
                cc.stroke(rim, with: .color(Color.white.opacity(0.7 * k)), lineWidth: max(0.6, r * 0.16))
            }
        }

        // shine: the disc lights up from inside, then settles
        if let sh = f.playing(.shine) {
            let k = BuddyKit.env(sh.p, 0.2, 0.55) * (1 - m)
            var c = ctx
            c.clip(to: f.path)
            c.fill(f.path, with: BuddyKit.radial([(0, Color(.sRGB, red: 1, green: 1, blue: 250 / 255, opacity: 0.85 * k)),
                                                       (1, Color(.sRGB, red: 1, green: 1, blue: 250 / 255, opacity: 0.35 * k))], .zero, 0, R * 1.1))
        }

        BuddyKit.cheeks(ctx, f, cy: f.ry * 0.2, floor: Self.blush)
        BuddyKit.bodyEyes(ctx, f, Face(cy: f.ry * 0.14 * m, tx: f.rx, ty: f.ry, ink: f.palette["ink"].color()))
    }
}
