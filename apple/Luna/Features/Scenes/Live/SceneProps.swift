import SwiftUI
import LunaDesign
import BuddyEngine

// MARK: - Props on the stage

/// Something a scene leaves on the stage: drawn in global points, behind the
/// buddy (`behind`) or in front of it. Ported from the world props in scenes.js.
@MainActor
protocol SceneProp: AnyObject {
    var dead: Bool { get }
    var behind: Bool { get }
    /// The rectangle its ink can reach, in global points: as it is now, or
    /// over its whole life. The director wakes only the screens a scene
    /// lands on, so ink outside it may never be drawn — too wide costs a
    /// frame, too narrow cuts the prop off. Nil when it cannot say, and
    /// every screen draws. `ScenePropRenderingTests` holds each to it.
    var bounds: CGRect? { get }
    func update(_ dt: CGFloat)
    func draw(_ ctx: GraphicsContext)
}

extension SceneProp { var behind: Bool { false } }

private func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { .random(in: a...b) }
private typealias K = BuddyKit

/// A square of half-side `r` around a point: what a turning prop can reach.
private func around(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2) }

/// A small puff kicked up sideways where a buddy lands.
@MainActor final class DustProp: SceneProp {
    private var t: CGFloat = 0
    private let p: CGPoint, dir: CGFloat, r = rnd(3, 5)
    var dead = false
    init(at p: CGPoint, dir: CGFloat) { self.p = p; self.dir = dir }
    /// 18 to its side and 6 up, swelling to 2.2 times its size.
    var bounds: CGRect? { CGRect(x: p.x - 18 - r * 2.2, y: p.y - 8 - r * 2.2, width: 36 + r * 4.4, height: 8 + r * 4.4) }
    func update(_ dt: CGFloat) { t += dt; if t > 0.45 { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        let k = t / 0.45
        ctx.fill(K.circle(p.x + dir * Ease.out(k) * 18, p.y - 2 - k * 6, r * (1 + k * 1.2)),
                 with: .color(Color(.sRGB, red: 235 / 255, green: 238 / 255, blue: 245 / 255, opacity: 0.5 * (1 - k))))
    }
}

/// Four-point stars twinkling in and out over an area.
@MainActor final class TwinklesProp: SceneProp {
    private struct Star { let x, y, d, s: CGFloat }
    private let stars: [Star], life: CGFloat
    private var t: CGFloat = 0
    var dead = false
    /// The area, and a star's arm (6) past its edge.
    let bounds: CGRect?
    init(_ r: CGRect, count: Int, life: CGFloat) {
        self.life = life
        bounds = r.insetBy(dx: -7, dy: -7)
        stars = (0..<count).map { _ in Star(x: rnd(r.minX, r.maxX), y: rnd(r.minY, r.maxY), d: rnd(0, life * 0.6), s: rnd(3, 6)) }
    }
    func update(_ dt: CGFloat) { t += dt; if t > life { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        for s in stars {
            let k = K.clamp((t - s.d) / 0.5, 0, 1) * (1 - K.smooth(life - 0.6, life, t))
            guard k > 0 else { continue }
            var c = ctx
            c.translateBy(x: s.x, y: s.y); c.rotate(by: .radians(t * 0.6))
            c.fill(K.star(s.s, s.s * 0.3), with: .color(Color(.sRGB, red: 1, green: 247 / 255, blue: 214 / 255, opacity: 0.9 * k * (0.6 + 0.4 * sin(t * 5 + s.x)))))
        }
    }
}

@MainActor final class ShootingStarProp: SceneProp {
    private let a: CGPoint, b: CGPoint, T: CGFloat
    private var t: CGFloat = 0
    var dead = false
    init(from a: CGPoint, to b: CGPoint, duration: CGFloat) { self.a = a; self.b = b; T = duration }
    /// Its whole path, and half its width with a round cap.
    var bounds: CGRect? { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).insetBy(dx: -3, dy: -3) }
    func update(_ dt: CGFloat) { t += dt; if t > T + 0.4 { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        let k = K.clamp(t / T, 0, 1), tail = max(0, k - 0.25)
        let h = CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k), s = CGPoint(x: a.x + (b.x - a.x) * tail, y: a.y + (b.y - a.y) * tail)
        var p = Path(); p.move(to: s); p.addLine(to: h)
        ctx.stroke(p, with: K.linear([(0, Color.white.opacity(0)), (1, Color.white.opacity(0.95))], s, h), style: StrokeStyle(lineWidth: 3, lineCap: .round))
    }
}

@MainActor final class SparkleProp: SceneProp {
    private let p: CGPoint, color: Color, r = rnd(4, 8)
    private var t: CGFloat = 0
    var dead = false
    init(at p: CGPoint, color: Color = .white) { self.p = p; self.color = color }
    /// Rises 10 as it turns; its arm is `r + 1` at its longest.
    var bounds: CGRect? { CGRect(x: p.x - r - 2, y: p.y - 10 - r - 2, width: r * 2 + 4, height: 10 + r * 2 + 4) }
    func update(_ dt: CGFloat) { t += dt; if t > 0.7 { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        let k = 1 - t / 0.7
        var c = ctx
        c.translateBy(x: p.x, y: p.y - t * 14); c.rotate(by: .radians(t * 3)); c.opacity *= k
        c.fill(K.star(r * k + 1, r * 0.3), with: .color(color))
    }
}

@MainActor final class PuffProp: SceneProp {
    private let p: CGPoint, r = rnd(5, 9), vx = rnd(-20, 20)
    private var t: CGFloat = 0
    var dead = false
    init(at p: CGPoint) { self.p = p }
    /// Up to 16 to either side and 16 up, swelling to 2.1 times its size.
    var bounds: CGRect? { CGRect(x: p.x - 16 - r * 2.2, y: p.y - 16 - r * 2.2, width: 32 + r * 4.4, height: 16 + r * 4.4) }
    func update(_ dt: CGFloat) { t += dt; if t > 0.8 { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        ctx.fill(K.circle(p.x + vx * t, p.y - t * 20, r * (1 + t * 1.4)), with: .color(Color(.sRGB, red: 220 / 255, green: 224 / 255, blue: 232 / 255, opacity: 0.55 * (1 - t / 0.8))))
    }
}

/// A small campfire on the floor: two crossed logs and three flame tongues that flicker on their own clock.
@MainActor final class CampfireProp: SceneProp {
    let x: CGFloat, y: CGFloat
    private let size: CGFloat
    private var t: CGFloat = 0
    var dead = false
    init(at p: CGPoint, size: CGFloat) { x = p.x; y = p.y; self.size = size }
    /// The logs' span to each side, the tallest flame above, the logs' thickness below.
    var bounds: CGRect? { CGRect(x: x - size * 0.4, y: y - size * 0.5, width: size * 0.8, height: size * 0.65) }
    func update(_ dt: CGFloat) { t += dt }
    func draw(_ ctx: GraphicsContext) {
        guard !dead else { return }
        var c = ctx
        c.translateBy(x: x, y: y)
        let S = size, w = S * 0.5
        for a: CGFloat in [-0.35, 0.35] {
            var log = c
            log.rotate(by: .radians(a))
            log.fill(K.roundedRect(-w / 2, -S * 0.08, w, S * 0.1, S * 0.04), with: .color(Color(hex: "#4A3421")))
        }
        for (i, col) in ["#FF7A2E", "#FFB347", "#FFE08A"].enumerated() {
            let fi = CGFloat(i), h = S * (0.36 - fi * 0.09) * (1 + 0.18 * sin(t * 9 + fi * 2.1)), hw = S * (0.16 - fi * 0.04)
            var flame = Path()
            flame.move(to: CGPoint(x: -hw, y: -S * 0.06))
            flame.addQuadCurve(to: CGPoint(x: sin(t * 7 + fi) * hw * 0.3, y: -h), control: CGPoint(x: -hw * 0.3, y: -h * 0.55))
            flame.addQuadCurve(to: CGPoint(x: hw, y: -S * 0.06), control: CGPoint(x: hw * 0.3, y: -h * 0.55))
            flame.closeSubpath()
            c.fill(flame, with: .color(Color(hex: col)))
        }
    }
}

@MainActor final class EmberSparkProp: SceneProp {
    private let p: CGPoint, vx = rnd(-40, 40), vy = rnd(-160, -80)
    private var t: CGFloat = 0
    var dead = false
    init(at p: CGPoint) { self.p = p }
    /// The fastest spark goes 36 to a side, 54 up and comes back 26 below.
    var bounds: CGRect? { CGRect(x: p.x - 41, y: p.y - 59, width: 82, height: 90) }
    func update(_ dt: CGFloat) { t += dt; if t > 0.9 { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        ctx.fill(K.circle(p.x + vx * t, p.y + vy * t + 120 * t * t, 2.6 * (1 - t / 0.9) + 0.6), with: .color(Color(.sRGB, red: 1, green: 0.7, blue: 0.24, opacity: 1 - t / 0.9)))
    }
}

/// A scan line sweeping down an area.
@MainActor final class ScanLineProp: SceneProp {
    private let r: CGRect, T: CGFloat, c: RGB
    private var t: CGFloat = 0
    var dead = false
    init(_ r: CGRect, duration: CGFloat, color: RGB) { self.r = r; T = duration; c = color }
    /// The area, and the 60 of glow the line trails above it at the start.
    var bounds: CGRect? { CGRect(x: r.minX, y: r.minY - 60, width: r.width, height: r.height + 62) }
    func update(_ dt: CGFloat) { t += dt; if t > T { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        let y = r.minY + r.height * Ease.inOut(K.clamp(t / T, 0, 1))
        ctx.fill(Path(CGRect(x: r.minX, y: y - 60, width: r.width, height: 60)), with: K.linear([(0, c.color(0)), (1, c.color(0.22))], CGPoint(x: 0, y: y - 60), CGPoint(x: 0, y: y)))
        ctx.fill(Path(CGRect(x: r.minX, y: y - 1.5, width: r.width, height: 3)), with: .color(c.color(0.9)))
    }
}

/// Something on a ledge that can be pushed off; it falls with gravity onto the next surface.
@MainActor final class PencilProp: SceneProp {
    var x: CGFloat, y: CGFloat
    private var vx: CGFloat = 0, vy: CGFloat = 0, rot: CGFloat = 0, vr: CGFloat = 0, falling = false
    private unowned let stage: any SceneStage
    var dead = false
    init(at p: CGPoint, stage: any SceneStage) { x = p.x; y = p.y - 4; self.stage = stage }
    /// 22 from its middle to the rubber, at whatever angle it tumbles.
    var bounds: CGRect? { around(x, y, 24) }
    func push(_ v: CGFloat) { vx = v; vy = -120; vr = v > 0 ? 9 : -9; falling = true }
    func update(_ dt: CGFloat) {
        guard falling else { return }
        vy += 1900 * dt; let prev = y
        x += vx * dt; y += vy * dt; rot += vr * dt; vx *= pow(0.5, dt)
        let g = stage.ground(x: x, from: prev + 3)
        if y + 4 >= g { y = g - 4; if vy > 500 { vy *= -0.3; vr *= 0.4 } else { falling = false; rot = (rot / .pi).rounded() * .pi } }
    }
    func draw(_ ctx: GraphicsContext) {
        var c = ctx
        c.translateBy(x: x, y: y); c.rotate(by: .radians(rot))
        c.fill(Path(CGRect(x: -18, y: -3, width: 30, height: 6)), with: .color(Color(hex: "#F6C344")))
        c.fill(Path(CGRect(x: -22, y: -3, width: 4, height: 6)), with: .color(Color(hex: "#F2A3A3")))
        c.fill(K.polygon([CGPoint(x: 12, y: -3), CGPoint(x: 19, y: 0), CGPoint(x: 12, y: 3)]), with: .color(Color(hex: "#E9D2A8")))
        c.fill(K.polygon([CGPoint(x: 17, y: -1), CGPoint(x: 19, y: 0), CGPoint(x: 17, y: 1)]), with: .color(Color(hex: "#333333")))
    }
}

/// A yarn ball that rolls along a surface, slows, and falls off the end.
@MainActor final class YarnProp: SceneProp {
    var x: CGFloat, y: CGFloat
    private var vx: CGFloat, vy: CGFloat = 0, rot: CGFloat = 0
    private(set) var resting = false
    private let r: CGFloat = 9
    private unowned let stage: any SceneStage
    var dead = false
    init(at p: CGPoint, speed: CGFloat, stage: any SceneStage) { x = p.x; y = p.y - 9; vx = speed; self.stage = stage }
    var bounds: CGRect? { around(x, y, r + 2) }
    func update(_ dt: CGFloat) {
        guard !resting else { return }
        vy += 1900 * dt; let prev = y
        x += vx * dt; y += vy * dt; rot += vx * dt / r; vx *= pow(0.55, dt)
        let g = stage.ground(x: x, from: prev + r - 1)
        if y + r >= g { y = g - r; vy = vy > 400 ? -vy * 0.3 : 0 }
        let c = stage.clamp(CGPoint(x: x, y: y), margin: r)
        if c.x != x { x = c.x; vx *= -0.5 }
        if abs(vx) < 8 && vy == 0 { resting = true }
    }
    func draw(_ ctx: GraphicsContext) {
        var c = ctx
        c.translateBy(x: x, y: y); c.rotate(by: .radians(rot))
        c.fill(K.circle(0, 0, r), with: .color(Color(hex: "#F28AB2")))
        for a: CGFloat in [-0.6, 0, 0.6] {
            c.stroke(K.ellipse(0, 0, r * 0.95, r * 0.45).applying(CGAffineTransform(rotationAngle: a)), with: .color(Color(.sRGB, red: 150 / 255, green: 40 / 255, blue: 90 / 255, opacity: 0.55)), lineWidth: 1.2)
        }
    }
}

/// A small rain cloud that follows the actor.
@MainActor final class CloudProp: SceneProp {
    private unowned let actor: SceneActor
    private var t: CGFloat = 0, leaving: CGFloat = 0
    private let drops = (0..<10).map { _ in (rnd(-22, 22), rnd(0, 1)) }
    var dead = false
    init(over a: SceneActor) { actor = a }
    /// Over the buddy's head, wherever it is: the puffs, and the rain down to its middle.
    var bounds: CGRect? {
        let cy = actor.y - actor.size * 1.15 - leaving * 80
        return CGRect(x: actor.x - 30, y: cy - 24, width: 61, height: 44 + actor.size * 0.6)
    }
    func leave() { leaving = 0.001 }
    func update(_ dt: CGFloat) { t += dt; if leaving > 0 { leaving += dt; if leaving > 0.8 { dead = true } } }
    func draw(_ ctx: GraphicsContext) {
        let k = 1 - K.clamp(leaving / 0.8, 0, 1), cx = actor.x, cy = actor.y - actor.size * 1.15 - leaving * 80
        var c = ctx
        c.opacity *= k
        if leaving == 0 {
            for d in drops {
                let u = (t * 1.6 + d.1).truncatingRemainder(dividingBy: 1)
                c.fill(Path(CGRect(x: cx + d.0, y: cy + 10 + u * actor.size * 0.6, width: 1.6, height: 6)), with: .color(Color(.sRGB, red: 120 / 255, green: 190 / 255, blue: 1, opacity: 0.85)))
            }
        }
        for (dx, dy, r) in [(-16.0, 2.0, 12.0), (0, -6, 16), (17, 2, 12), (0, 6, 12)] as [(CGFloat, CGFloat, CGFloat)] {
            c.fill(K.circle(cx + dx, cy + dy, r), with: .color(Color(hex: "#E9EEF6")))
        }
    }
}

@MainActor final class SunspotProp: SceneProp {
    private let x0: CGFloat, y0: CGFloat
    private var t: CGFloat = 0, out: CGFloat = 0
    var dead = false
    init(x: CGFloat, y: CGFloat) { x0 = x; y0 = y }
    /// The beam from 400 above, and the pool of light it ends in.
    var bounds: CGRect? { CGRect(x: x0 - 71, y: y0 - 401, width: 124, height: 408) }
    func fade() { out = 0.001 }
    func update(_ dt: CGFloat) { t += dt; if out > 0 { out += dt; if out > 0.6 { dead = true } } }
    func draw(_ ctx: GraphicsContext) {
        let k = K.clamp(t / 0.6, 0, 1) * (1 - K.clamp(out / 0.6, 0, 1))
        var beam = ctx; beam.opacity *= k * 0.18
        beam.fill(K.polygon([CGPoint(x: x0 - 70, y: y0 - 400), CGPoint(x: x0 + 30, y: y0 - 400), CGPoint(x: x0 + 50, y: y0), CGPoint(x: x0 - 50, y: y0)]), with: .color(Color(hex: "#FFE58A")))
        var spot = ctx; spot.opacity *= k * 0.6
        spot.fill(K.ellipse(x0, y0, 52, 6), with: .color(Color(hex: "#FFE58A")))
    }
}

/// A tiny terminal window that types its lines one character at a time.
@MainActor final class MiniTermProp: SceneProp {
    private let p: CGPoint, lines: [String]
    private var t: CGFloat = 0, closing: CGFloat = 0
    var dead = false
    init(at p: CGPoint, lines: [String]) { self.p = p; self.lines = lines }
    /// The window (190 × 96) and its shadow — or its text, where a line is
    /// longer or there are more of them than the window holds: an em a
    /// character is more than any glyph of a 10-point font takes.
    var bounds: CGRect? {
        let longest = CGFloat(lines.map(\.count).max() ?? 0)
        return CGRect(x: p.x - 96, y: p.y - 49, width: max(195, 12 + longest * 10), height: max(103, 37 + CGFloat(lines.count) * 15))
    }
    func close() { closing = 0.001 }
    func update(_ dt: CGFloat) { t += dt; if closing > 0 { closing += dt; if closing > 0.3 { dead = true } } }
    func draw(_ ctx: GraphicsContext) {
        let k = min(1, t / 0.2) * (1 - K.clamp(closing / 0.3, 0, 1)), w: CGFloat = 190, h: CGFloat = 96
        var c = ctx
        c.translateBy(x: p.x, y: p.y); c.scaleBy(x: k, y: k)
        c.fill(K.roundedRect(-w / 2 + 3, -h / 2 + 5, w, h, 8), with: .color(Color.black.opacity(0.25)))
        c.fill(K.roundedRect(-w / 2, -h / 2, w, h, 8), with: .color(Color(hex: "#0E1116")))
        c.fill(K.roundedRect(-w / 2, -h / 2, w, 16, 8), with: .color(Color(hex: "#262B33")))
        for (i, col) in ["#FF5F57", "#FEBC2E", "#28C840"].enumerated() { c.fill(K.circle(-w / 2 + 10 + CGFloat(i) * 11, -h / 2 + 8, 3), with: .color(Color(hex: col))) }
        var n = Int(t * 22)
        for (i, l) in lines.enumerated() {
            let shown = String(l.prefix(max(0, n))); n -= l.count + 4
            c.draw(Text(shown).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(Color(hex: "#7CFFB2")),
                   at: CGPoint(x: -w / 2 + 10, y: -h / 2 + 28 + CGFloat(i) * 15), anchor: .leading)
        }
    }
}

/// Wind streaks across an area.
@MainActor final class WindProp: SceneProp {
    private let r: CGRect, T: CGFloat
    private let streaks: [(y: CGFloat, o: CGFloat, l: CGFloat)]
    private var t: CGFloat = 0
    var dead = false
    init(_ r: CGRect, duration: CGFloat) {
        self.r = r; T = duration
        streaks = (0..<14).map { _ in (rnd(r.minY + 40, r.maxY - 20), rnd(0, 1), rnd(40, 110)) }
    }
    /// A streak blows in from 100 before the area and out 100 past it, up
    /// to 110 long: onto the next display, where there is one.
    var bounds: CGRect? { CGRect(x: r.minX - 102, y: r.minY + 32, width: r.width + 314, height: r.height - 50) }
    func update(_ dt: CGFloat) { t += dt; if t > T { dead = true } }
    func draw(_ ctx: GraphicsContext) {
        let k = 1 - K.smooth(T - 0.5, T, t)
        for s in streaks {
            let u = (t * 0.9 + s.o).truncatingRemainder(dividingBy: 1), sx = r.minX + u * (r.width + 200) - 100
            var p = Path(); p.move(to: CGPoint(x: sx, y: s.y)); p.addQuadCurve(to: CGPoint(x: sx + s.l, y: s.y), control: CGPoint(x: sx + s.l * 0.5, y: s.y - 6))
            ctx.stroke(p, with: .color(Color.white.opacity(0.35 * k)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }
}

/// Kai's wig, blown off: carried by the wind, then it falls and waits to be picked up.
@MainActor final class WigProp: SceneProp {
    var x: CGFloat, y: CGFloat
    private var vx: CGFloat = 300, vy: CGFloat = -140, rot: CGFloat = 0
    private(set) var landed = false
    private let S: CGFloat
    private unowned let stage: any SceneStage
    var dead = false
    init(at p: CGPoint, size: CGFloat, stage: any SceneStage) { x = p.x; y = p.y; S = size; self.stage = stage }
    /// 0.63 of the buddy's size from its middle to its tips, as it tumbles.
    var bounds: CGRect? { around(x, y, S * 0.7 + 1) }
    func update(_ dt: CGFloat) {
        guard !landed else { return }
        vy += 600 * dt; vx *= pow(0.45, dt); let prev = y
        x += vx * dt; y += vy * dt; rot = sin(x * 0.03) * 0.5
        x = stage.clamp(CGPoint(x: x, y: y), margin: S * 0.4).x
        let g = stage.ground(x: x, from: prev + S * 0.2)
        if y + S * 0.18 >= g { y = g - S * 0.18; landed = true; rot = 0 }
    }
    func draw(_ ctx: GraphicsContext) {
        var c = ctx
        c.translateBy(x: x, y: y); c.rotate(by: .radians(rot))
        let ax = S * 0.58, ay = S * 0.36
        let pts = (0...60).map { i -> CGPoint in let a = .pi + CGFloat(i) / 60 * .pi, l = 1 + 0.07 * cos(13 * a); return CGPoint(x: cos(a) * ax * l, y: sin(a) * ay * l + ay * 0.3) }
        c.fill(K.polygon(pts), with: K.linear([(0, Color(hex: "#44322A")), (1, Color(hex: "#1F140F"))], CGPoint(x: 0, y: -ay), CGPoint(x: 0, y: ay)))
    }
}

/// Stars appearing one by one, to be counted.
@MainActor final class CountStarsProp: SceneProp {
    private let r: CGRect, n: Int, every: CGFloat
    private(set) var stars: [CGPoint] = []
    private var born: [CGFloat] = []
    private var t: CGFloat = 0
    var dead = false
    init(_ r: CGRect, count: Int, every: CGFloat) { self.r = r; n = count; self.every = every }
    /// The area's upper half, where the stars come out, and a star's arm (6).
    var bounds: CGRect? { CGRect(x: r.minX, y: r.minY - 3, width: r.width, height: r.height * 0.45 + 14) }
    func update(_ dt: CGFloat) {
        t += dt
        if stars.count < n && t > every * CGFloat(stars.count + 1) {
            stars.append(CGPoint(x: rnd(r.minX + 40, r.maxX - 40), y: rnd(r.minY + 4, r.minY + r.height * 0.45))); born.append(t)
        }
    }
    func draw(_ ctx: GraphicsContext) {
        for (s, b) in zip(stars, born) {
            let k = min(1, (t - b) / 0.3)
            var c = ctx; c.translateBy(x: s.x, y: s.y); c.scaleBy(x: k, y: k)
            c.fill(K.star(6, 2.6), with: .color(Color(hex: "#FFE7A3")))
        }
    }
}

/// Chip's defrag: a grid of blocks that sorts itself by colour.
@MainActor final class BlocksProp: SceneProp {
    private let p: CGPoint
    private let palette = [BotState.working.hex, BotState.finished.hex, BotState.approval.hex, BotState.dizzy.hex]
    private var cells: [Int]
    private var t: CGFloat = 0, next: CGFloat = 0.25
    var dead = false
    init(at p: CGPoint) { self.p = p; cells = (0..<12).map { $0 % 4 }.shuffled() }
    /// Four by three cells of 14, on a plate 4 wider all round.
    var bounds: CGRect? { CGRect(x: p.x - 5, y: p.y - 5, width: 64, height: 50) }
    func update(_ dt: CGFloat) {
        t += dt
        guard t > next else { return }
        next += 0.22
        if let i = (0..<cells.count - 1).first(where: { cells[$0] > cells[$0 + 1] }) { cells.swapAt(i, i + 1) }
    }
    func draw(_ ctx: GraphicsContext) {
        ctx.fill(K.roundedRect(p.x - 4, p.y - 4, 4 * 14 + 6, 3 * 14 + 6, 5), with: .color(Color.white.opacity(0.08)))
        for (i, c) in cells.enumerated() {
            ctx.fill(K.roundedRect(p.x + CGFloat(i % 4) * 14, p.y + CGFloat(i / 4) * 14, 11, 11, 2), with: .color(Color(hex: palette[c])))
        }
    }
}

@MainActor final class ToyMouseProp: SceneProp {
    var x: CGFloat
    private let y: CGFloat, r: CGRect
    private var vx: CGFloat = -90
    var dead = false
    init(in r: CGRect, floor: CGFloat) { self.r = r; y = floor; x = r.minX + r.width * 0.7 }
    /// Its tail trails 25 behind, whichever way it runs; its ear is 16 up.
    var bounds: CGRect? { CGRect(x: x - 26, y: y - 17, width: 52, height: 19) }
    func update(_ dt: CGFloat) { x += vx * dt; if x < r.minX + 40 || x > r.maxX - 40 { vx *= -1 } }
    func draw(_ ctx: GraphicsContext) {
        var c = ctx
        c.translateBy(x: x, y: y); c.scaleBy(x: vx >= 0 ? 1 : -1, y: 1)
        let grey = Color(hex: "#9AA3B2")
        c.fill(K.ellipse(0, -6, 11, 7), with: .color(grey)); c.fill(K.circle(-7, -12, 3.5), with: .color(grey))
        var tail = Path(); tail.move(to: CGPoint(x: 11, y: -5)); tail.addQuadCurve(to: CGPoint(x: 24, y: -4), control: CGPoint(x: 20, y: -12))
        c.stroke(tail, with: .color(grey), lineWidth: 1.5)
    }
}

/// Pixel's matrix rain, behind it in the island.
@MainActor final class MatrixRainProp: SceneProp {
    private let r: CGRect
    /// Where each column falls, where it started and how fast.
    let cols: [(x: CGFloat, o: CGFloat, s: CGFloat)]
    private(set) var t: CGFloat = 0
    var dead = false
    let behind = true
    /// Each glyph resolved the first time it falls, by its code point. The
    /// rain is 110 glyphs a frame out of some ninety, and building and
    /// resolving a `Text` for each one, every frame, was most of its cost.
    /// A resolved text belongs to the display it was resolved for: on
    /// another, they are resolved again.
    private var glyphs: [Int: GraphicsContext.ResolvedText] = [:]
    private var glyphScale: CGFloat = 0
    init(_ r: CGRect) { self.r = r; cols = (0..<22).map { i in (r.minX + 12 + CGFloat(i) * (r.width - 24) / 21, rnd(0, 1), rnd(0.6, 1.2)) } }
    /// Glyphs wrap from 20 above the area to 10 below it, half a glyph more each way.
    var bounds: CGRect? { CGRect(x: r.minX, y: r.minY - 32, width: r.width, height: r.height + 54) }
    func update(_ dt: CGFloat) { t += dt }
    func draw(_ ctx: GraphicsContext) {
        let scale = ctx.environment.displayScale
        if scale != glyphScale { glyphs.removeAll(keepingCapacity: true); glyphScale = scale }
        var c = ctx
        for col in cols {
            for j in 0..<5 {
                let y = r.minY + (t * col.s * 80 + col.o * r.height + CGFloat(j) * 13).truncatingRemainder(dividingBy: r.height + 30) - 20
                let code = 0x30A0 + (Int(col.x * 7) + j * 13 + Int(t * 6)) % 90
                // The same green for all five; the trail fades through the context.
                c.opacity = ctx.opacity * (0.12 + 0.12 * Double(j))
                c.draw(glyph(code, in: ctx), at: CGPoint(x: col.x, y: y))
            }
        }
    }

    private func glyph(_ code: Int, in ctx: GraphicsContext) -> GraphicsContext.ResolvedText {
        if let g = glyphs[code] { return g }
        let g = ctx.resolve(Text(String(UnicodeScalar(code).map(Character.init) ?? "ア")).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundColor(Color(.sRGB, red: 124 / 255, green: 1, blue: 178 / 255)))
        glyphs[code] = g
        return g
    }
}

@MainActor final class ToasterProp: SceneProp {
    private let p: CGPoint
    private var t: CGFloat = 0
    var dead = false
    init(at p: CGPoint) { self.p = p }
    /// The toaster, and the toast at the top of its pop, 62 above the floor.
    var bounds: CGRect? { CGRect(x: p.x - 23, y: p.y - 63, width: 46, height: 64) }
    func update(_ dt: CGFloat) { t += dt }
    func draw(_ ctx: GraphicsContext) {
        let pop = t > 2.4 ? min(1, (t - 2.4) / 0.25) : 0
        let ty = p.y - 22 - pop * 26 + (pop >= 1 ? min(10, (t - 2.65) * 40) : 0), k = min(1, t / 2.4)
        ctx.fill(K.roundedRect(p.x - 12, ty - 14, 24, 20, 4), with: .color(Color(.sRGB, red: (226 - 60 * k) / 255, green: (180 - 70 * k) / 255, blue: 120 / 255, opacity: 1)))
        ctx.fill(K.roundedRect(p.x - 22, p.y - 26, 44, 26, 7), with: .color(Color(hex: "#C9CED6")))
        ctx.fill(Path(CGRect(x: p.x - 14, y: p.y - 26, width: 28, height: 3)), with: .color(Color(hex: "#8A93A5")))
    }
}

/// A speech balloon that types a line, then pops before it is finished —
/// Memo starting a tip and thinking better of it.
@MainActor final class BalloonProp: SceneProp {
    private unowned let actor: SceneActor
    private let text: String, popAt: CGFloat
    private var t: CGFloat = 0, popped: CGFloat = 0
    var dead = false
    /// The line as wrapped for a buddy of one size: it was split into words
    /// and wrapped again every frame. The buddy's size decides where the
    /// lines break, so a buddy of another size has it wrapped again.
    private var wrapped: (size: CGFloat, lines: [String], longest: CGFloat)?
    init(over a: SceneActor, text: String, popAt: CGFloat) { actor = a; self.text = text; self.popAt = popAt }

    /// `text` in lines no wider than 2.6 buddies, a letter counted as 0.52 of the font's size.
    nonisolated static func wrap(_ text: String, size S: CGFloat) -> [String] {
        let fs = max(10, S * 0.19)
        var lines = [""]
        for w in text.split(separator: " ").map(String.init) {
            let t2 = lines[lines.count - 1].isEmpty ? w : lines[lines.count - 1] + " " + w
            if CGFloat(t2.count) * fs * 0.52 > S * 2.6 && !lines[lines.count - 1].isEmpty { lines.append(w) } else { lines[lines.count - 1] = t2 }
        }
        return lines
    }

    private func wrappedLines(for S: CGFloat) -> (lines: [String], longest: CGFloat) {
        if let w = wrapped, w.size == S { return (w.lines, w.longest) }
        let l = Self.wrap(text, size: S), longest = CGFloat(l.map(\.count).max() ?? 0)
        wrapped = (S, l, longest)
        return (l, longest)
    }

    /// The balloon by the buddy's head, a quarter larger as it pops. Its own
    /// width is a guess at the text's: an em a letter is more than any line
    /// takes, should the guess be short.
    var bounds: CGRect? {
        let S = actor.size, fs = max(10, S * 0.19), w = wrappedLines(for: S)
        let height = CGFloat(w.lines.count) * fs * 1.3 + fs * 0.9, width = max(w.longest * fs * 0.52 + fs * 1.6, fs * 0.8 + w.longest * fs)
        // It grows and pops about the root of its tail.
        let ax = actor.x + S * 0.35, ay = actor.y - S * 0.75, s: CGFloat = 1.25
        return CGRect(x: ax - fs * 0.2 * s - 1, y: ay - height * s - 1, width: (fs * 0.2 + width) * s + 2, height: (height + fs * 0.9) * s + 2)
    }
    func update(_ dt: CGFloat) {
        t += dt
        if t > popAt && popped == 0 { popped = 0.001 }
        if popped > 0 { popped += dt; if popped > 0.35 { dead = true } }
    }
    func draw(_ ctx: GraphicsContext) {
        let S = actor.size, fs = max(10, S * 0.19), k = min(1, t / 0.25)
        let pk: CGFloat = popped > 0 ? 1 + Ease.out(min(1, popped / 0.35)) * 0.25 : 1, al: CGFloat = popped > 0 ? 1 - min(1, popped / 0.35) : 1
        let (lines, longest) = wrappedLines(for: S)
        let width = longest * fs * 0.52 + fs * 1.6, height = CGFloat(lines.count) * fs * 1.3 + fs * 0.9
        let bx = actor.x + S * 0.35, by = actor.y - S * 0.75 - height
        var c = ctx
        c.opacity *= al
        c.translateBy(x: bx, y: by + height); c.scaleBy(x: k * pk, y: k * pk); c.translateBy(x: -bx, y: -(by + height))
        c.fill(K.roundedRect(bx, by, width, height, min(height / 2, fs * 1.2)), with: .color(.white))
        c.fill(K.polygon([CGPoint(x: bx + fs * 0.7, y: by + height - 1), CGPoint(x: bx - fs * 0.2, y: by + height + fs * 0.9), CGPoint(x: bx + fs * 1.8, y: by + height - 1)]), with: .color(.white))
        var n = Int(max(0, t - 0.2) * 24)
        for (i, l) in lines.enumerated() {
            let part = String(l.prefix(max(0, n))); n -= l.count + 1
            c.draw(Text(part).font(.system(size: fs, weight: .semibold)).foregroundColor(Color(hex: "#16181E")),
                   at: CGPoint(x: bx + fs * 0.8, y: by + fs * 0.45 + CGFloat(i) * fs * 1.3), anchor: .topLeading)
        }
    }
}

/// A sheet of lined paper that drifts down onto a surface and stands there, to be clipped.
@MainActor final class PaperSheetProp: SceneProp {
    private let x0: CGFloat, y0: CGFloat, S: CGFloat
    private var x: CGFloat, y: CGFloat, rot: CGFloat = 0.4, t: CGFloat = 0
    private(set) var landed = false
    var lift: CGFloat = 0
    private var gone: CGFloat = 0
    var dead = false
    var top: CGFloat { y - S * 1.35 }
    let behind = true
    init(x: CGFloat, floor: CGFloat, size: CGFloat) { x0 = x; y0 = floor; S = size; self.x = x; y = floor - size * 3 }
    /// From its foot to its far top corner, and its shadow, as it sways down.
    var bounds: CGRect? { around(x, y - lift, hypot(S * 0.525 + 3, S * 1.35) + 2) }
    func leave() { gone = 0.001 }
    func update(_ dt: CGFloat) {
        t += dt
        if !landed {
            y = min(y0, y + dt * S * 2.2)
            let k = 1 - min(1, t / 1.4)
            x = x0 + sin(t * 3) * S * 0.4 * k; rot = sin(t * 3.2) * 0.35 * k
            if y >= y0 { landed = true; rot = 0; x = x0 }
        }
        if gone > 0 { gone += dt; if gone > 0.5 { dead = true } }
    }
    func draw(_ ctx: GraphicsContext) {
        let w = S * 1.05, h = S * 1.35
        var c = ctx
        c.opacity *= 1 - min(1, gone / 0.5)
        c.translateBy(x: x, y: y - lift); c.rotate(by: .radians(rot))
        c.fill(K.roundedRect(-w / 2 + 3, -h + 4, w, h, 3), with: .color(Color.black.opacity(0.18)))
        c.fill(K.roundedRect(-w / 2, -h, w, h, 3), with: .color(Color(hex: "#FFFEF8")))
        var lines = Path()
        for i in 1..<9 { let ly = -h + CGFloat(i) * h / 9; lines.move(to: CGPoint(x: -w / 2 + 4, y: ly)); lines.addLine(to: CGPoint(x: w / 2 - 4, y: ly)) }
        c.stroke(lines, with: .color(Color(.sRGB, red: 96 / 255, green: 165 / 255, blue: 250 / 255, opacity: 0.45)), lineWidth: 1)
        var margin = Path(); margin.move(to: CGPoint(x: -w / 2 + S * 0.18, y: -h + 3)); margin.addLine(to: CGPoint(x: -w / 2 + S * 0.18, y: -3))
        c.stroke(margin, with: .color(Color(.sRGB, red: 244 / 255, green: 80 / 255, blue: 94 / 255, opacity: 0.5)), lineWidth: 1)
    }
}

// MARK: - The contact shadow

/// How far below a buddy's feet its contact shadow still shows: the director
/// counts that far down as part of where the buddy draws.
let contactShadowReach: CGFloat = 320

/// The soft shadow under a buddy on whatever it would land on: dark when
/// standing, smaller and fainter the higher it is.
@MainActor
func drawContactShadow(_ ctx: GraphicsContext, actor a: SceneActor, stage: any SceneStage) {
    guard a.out, a.behind == nil, a.alpha > 0.2 else { return }
    let feet = a.y + a.foot, g = stage.ground(x: a.x, from: feet - 2), h = max(0, g - feet)
    guard h <= contactShadowReach else { return }
    let k = 1 - min(1, h / 240), w = a.size * 0.4 * (0.55 + 0.45 * k), al = 0.34 * k * a.alpha
    var c = ctx
    c.translateBy(x: a.x, y: g); c.scaleBy(x: 1, y: 0.22)
    c.fill(K.circle(0, 0, w), with: K.radial([(0, Color(.sRGB, red: 8 / 255, green: 10 / 255, blue: 20 / 255, opacity: al)),
                                               (0.6, Color(.sRGB, red: 8 / 255, green: 10 / 255, blue: 20 / 255, opacity: al * 0.55)),
                                               (1, Color(.sRGB, red: 8 / 255, green: 10 / 255, blue: 20 / 255, opacity: 0))], .zero, 0, w))
}

// MARK: - Held props

/// What the buddy holds: drawn with it, relative to its size.
struct HeldProp {
    enum Kind { case book, juggle, broom, telescope, cloth, candle, marshmallow, mug, phone, wateringCan, sunglasses, placard, envelope, stopwatch }
    var kind: Kind
    var t: CGFloat = 0
    /// Raised high on the way over (event props), lowered on arrival.
    var raise: CGFloat = 1
    var alpha: CGFloat = 1
    var toast: CGFloat = 0
    var lit = true
    var event: SceneEvent? = nil
}

/// A small line icon, centred on (cx, cy), `s` wide — for the placard.
func drawSceneIcon(_ ctx: GraphicsContext, _ name: String, _ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat, _ col: Color) {
    var c = ctx
    c.translateBy(x: cx, y: cy)
    let u = s / 2, st = StrokeStyle(lineWidth: max(1.3, s * 0.11), lineCap: .round, lineJoin: .round)
    func line(_ pts: [CGPoint]) -> Path { var p = Path(); p.addLines(pts); return p }
    switch name {
    case "sun":
        c.fill(K.circle(0, 0, u * 0.42), with: .color(col))
        for i in 0..<8 { let a = CGFloat(i) / 8 * .pi * 2; c.stroke(line([CGPoint(x: cos(a) * u * 0.65, y: sin(a) * u * 0.65), CGPoint(x: cos(a) * u * 0.92, y: sin(a) * u * 0.92)]), with: .color(col), style: st) }
    case "check":
        c.stroke(K.circle(0, 0, u * 0.85), with: .color(col), style: st)
        c.stroke(line([CGPoint(x: -u * 0.38, y: 0), CGPoint(x: -u * 0.08, y: u * 0.3), CGPoint(x: u * 0.42, y: -u * 0.3)]), with: .color(col), style: st)
    case "pr":
        for p in [CGPoint(x: -u * 0.45, y: -u * 0.6), CGPoint(x: -u * 0.45, y: u * 0.6), CGPoint(x: u * 0.45, y: u * 0.6)] { c.stroke(K.circle(p.x, p.y, u * 0.22), with: .color(col), style: st) }
        c.stroke(line([CGPoint(x: -u * 0.45, y: -u * 0.38), CGPoint(x: -u * 0.45, y: u * 0.38)]), with: .color(col), style: st)
        var hook = Path(); hook.move(to: CGPoint(x: u * 0.45, y: u * 0.38)); hook.addLine(to: CGPoint(x: u * 0.45, y: -u * 0.2)); hook.addQuadCurve(to: CGPoint(x: u * 0.05, y: -u * 0.55), control: CGPoint(x: u * 0.45, y: -u * 0.55))
        c.stroke(hook, with: .color(col), style: st)
        c.stroke(line([CGPoint(x: u * 0.22, y: -u * 0.75), CGPoint(x: u * 0.02, y: -u * 0.55), CGPoint(x: u * 0.22, y: -u * 0.35)]), with: .color(col), style: st)
    default:   // timer
        c.stroke(K.circle(0, u * 0.1, u * 0.72), with: .color(col), style: st)
        c.stroke(line([CGPoint(x: 0, y: u * 0.1), CGPoint(x: 0, y: -u * 0.28)]), with: .color(col), style: st)
        c.stroke(line([CGPoint(x: -u * 0.22, y: -u * 0.88), CGPoint(x: u * 0.22, y: -u * 0.88)]), with: .color(col), style: st)
    }
}

/// Draws what the buddy holds, with shading.
@MainActor
func drawHeldProp(_ ctx: GraphicsContext, actor a: SceneActor, _ h: HeldProp) {
    let S = a.size, x = a.x, y = a.y
    var c = ctx
    c.opacity *= a.alpha * h.alpha
    switch h.kind {
    case .book:
        let cx = x, cy = y + S * 0.34, w = S * 0.4, ht = S * 0.28
        c.fill(K.roundedRect(cx - w - 3, cy - ht / 2 - 2, w * 2 + 6, ht + 5, 4), with: K.linear([(0, Color(hex: BotState.thinking.hex)), (1, Color(hex: "#5B21B6"))], CGPoint(x: 0, y: cy - ht), CGPoint(x: 0, y: cy + ht)))
        for sd: CGFloat in [-1, 1] {
            var page = Path()
            page.move(to: CGPoint(x: cx, y: cy - ht / 2 + 2)); page.addQuadCurve(to: CGPoint(x: cx + sd * w, y: cy - ht / 2), control: CGPoint(x: cx + sd * w * 0.5, y: cy - ht / 2 - 3))
            page.addLine(to: CGPoint(x: cx + sd * w, y: cy + ht / 2)); page.addQuadCurve(to: CGPoint(x: cx, y: cy + ht / 2), control: CGPoint(x: cx + sd * w * 0.5, y: cy + ht / 2 - 3)); page.closeSubpath()
            c.fill(page, with: .color(Color(hex: "#FBFAF8")))
            for i in 0..<4 { c.fill(Path(CGRect(x: cx + (sd > 0 ? S * 0.05 : -w + S * 0.04), y: cy - ht / 2 + 5 + CGFloat(i) * S * 0.055, width: w - S * 0.1, height: 1.1)), with: .color(Color(.sRGB, red: 60 / 255, green: 60 / 255, blue: 70 / 255, opacity: 0.28))) }
        }
    case .juggle:
        for (i, col) in [BotState.error.hex, BotState.working.hex, BotState.approval.hex].enumerated() {
            let ph = h.t * 1.2 + CGFloat(i) / 3, u = ph.truncatingRemainder(dividingBy: 1), side: CGFloat = Int(ph) % 2 == 1 ? 1 : -1, r = S * 0.08
            let bx = x + side * S * 0.45 * cos(u * .pi), by = y - S * 0.55 - sin(u * .pi) * S * 0.6, base = RGB(hex: col)
            c.fill(K.circle(bx, by, r), with: K.radial([(0, base.mix(.white, 0.5).color()), (1, base.color())], CGPoint(x: bx - r * 0.35, y: by - r * 0.35), 0, r))
        }
    case .broom:
        var b = c
        b.translateBy(x: x + S * 0.45, y: y - S * 0.1); b.rotate(by: .radians(0.5 + sin(h.t * 7) * 0.35))
        b.fill(K.roundedRect(-2, -S * 0.22, 4, S * 0.8, 2), with: .color(Color(hex: "#A16207")))
        b.fill(Path(CGRect(x: -S * 0.09, y: S * 0.52, width: S * 0.18, height: S * 0.05)), with: .color(Color(hex: "#64748B")))
        b.fill(K.polygon([CGPoint(x: -S * 0.1, y: S * 0.56), CGPoint(x: S * 0.1, y: S * 0.56), CGPoint(x: S * 0.17, y: S * 0.82), CGPoint(x: -S * 0.17, y: S * 0.82)]),
               with: K.linear([(0, Color(hex: "#FDE68A")), (1, Color(hex: "#D97706"))], CGPoint(x: 0, y: S * 0.56), CGPoint(x: 0, y: S * 0.82)))
    case .telescope:
        var legs = Path()
        let top = CGPoint(x: x + S * 0.55, y: y + S * 0.12)
        for e in [CGPoint(x: x + S * 0.42, y: y + S * 0.5), CGPoint(x: x + S * 0.7, y: y + S * 0.5), CGPoint(x: x + S * 0.56, y: y + S * 0.52)] { legs.move(to: top); legs.addLine(to: e) }
        c.stroke(legs, with: .color(Color(hex: "#475569")), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        var tube = c
        tube.translateBy(x: x + S * 0.5, y: y + S * 0.1); tube.rotate(by: .radians(-0.7))
        tube.fill(K.roundedRect(-S * 0.05, -S * 0.07, S * 0.5, S * 0.14, S * 0.03), with: K.linear([(0, Color(hex: "#FDE68A")), (0.5, Color(hex: "#D4A72C")), (1, Color(hex: "#8A6A16"))], CGPoint(x: 0, y: -S * 0.09), CGPoint(x: 0, y: S * 0.09)))
        tube.fill(K.roundedRect(S * 0.42, -S * 0.1, S * 0.16, S * 0.2, S * 0.04), with: .color(Color(hex: "#94A3B8")))
    case .cloth:
        let cx = x + S * 0.42 + sin(h.t * 14) * S * 0.05, cy = y + S * 0.38
        c.fill(K.roundedRect(cx - S * 0.13, cy - S * 0.08, S * 0.26, S * 0.16, 4), with: K.linear([(0, Color(hex: "#93C5FD")), (1, Color(hex: "#3B82F6"))], CGPoint(x: cx - S * 0.13, y: cy), CGPoint(x: cx + S * 0.13, y: cy)))
    case .candle:
        let cx = x + S * 0.42, cy = y + S * 0.1
        c.fill(K.roundedRect(cx - 3.5, cy - S * 0.05, 7, S * 0.3, 2), with: .color(Color(hex: "#F1EFE8")))
        c.fill(K.roundedRect(cx - 8, cy + S * 0.24, 16, 4, 2), with: .color(Color(hex: "#B07A36")))
        if h.lit {
            let f = 1 + 0.15 * sin(h.t * 20), fy = cy - S * 0.14
            c.fill(K.ellipse(cx, fy, 4 * f, 7.5 * f), with: K.radial([(0, Color(hex: "#FFF7D6")), (0.5, Color(hex: "#FFC14D")), (1, Color(.sRGB, red: 1, green: 0.47, blue: 0.16, opacity: 0))], CGPoint(x: cx, y: fy + 3), 0, 7 * f))
        }
    case .marshmallow:
        let k = K.clamp(h.toast, 0, 1), mx = x + S * 0.8, my = y - S * 0.28
        var stick = Path(); stick.move(to: CGPoint(x: x + S * 0.2, y: y + S * 0.2)); stick.addLine(to: CGPoint(x: mx - S * 0.04, y: my + S * 0.04))
        c.stroke(stick, with: .color(Color(hex: "#92400E")), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        let top = RGB((255 - 110 * k) / 255, (250 - 150 * k) / 255, (240 - 200 * k) / 255), side = RGB((235 - 130 * k) / 255, (226 - 160 * k) / 255, (212 - 190 * k) / 255)
        c.fill(K.roundedRect(mx - S * 0.09, my - S * 0.08, S * 0.18, S * 0.16, S * 0.05), with: K.linear([(0, top.color()), (1, side.color())], CGPoint(x: 0, y: my - S * 0.09), CGPoint(x: 0, y: my + S * 0.09)))
    case .mug:
        let cx = x + S * 0.44, cy = y + S * 0.2, w = S * 0.24, ht = S * 0.26
        var handle = Path(); handle.addArc(center: CGPoint(x: cx + w * 0.55, y: cy + S * 0.01), radius: S * 0.07, startAngle: .radians(-1.25), endAngle: .radians(1.25), clockwise: false)
        c.stroke(handle, with: .color(Color(hex: "#E5E7EB")), lineWidth: S * 0.045)
        c.fill(K.roundedRect(cx - w / 2, cy - ht / 2, w, ht, S * 0.04), with: K.linear([(0, .white), (0.6, Color(hex: "#F3F4F6")), (1, Color(hex: "#C7CBD3"))], CGPoint(x: cx - w / 2, y: 0), CGPoint(x: cx + w / 2, y: 0)))
        c.fill(Path(CGRect(x: cx - w / 2, y: cy - ht * 0.05, width: w, height: S * 0.035)), with: .color(Color(hex: BotState.error.hex)))
        c.fill(K.ellipse(cx, cy - ht / 2 + S * 0.012, w * 0.42, S * 0.025), with: .color(Color(hex: "#5B2E12")))
        for o: CGFloat in [-0.05, 0.05] {
            var steam = Path()
            for i in 0...10 { let u = CGFloat(i) / 10, p = CGPoint(x: cx + o * S + sin(u * 6 + h.t * 4 + o * 40) * 3, y: cy - ht / 2 - 2 - u * S * 0.32); if i == 0 { steam.move(to: p) } else { steam.addLine(to: p) } }
            c.stroke(steam, with: .color(Color.white.opacity(0.5)), lineWidth: 1.6)
        }
    case .phone:
        let cx = x + S * 0.36, cy = y + S * 0.26, w = S * 0.21, ht = S * 0.36
        c.fill(K.roundedRect(cx - w / 2, cy - ht / 2, w, ht, S * 0.05), with: .color(Color(hex: "#1F2937")))
        c.fill(K.roundedRect(cx - w / 2 + 2, cy - ht / 2 + 2, w - 4, ht - 4, S * 0.04), with: K.linear([(0, Color(hex: "#60A5FA")), (1, Color(hex: BotState.thinking.hex))], CGPoint(x: 0, y: cy - ht / 2), CGPoint(x: 0, y: cy + ht / 2)))
        for i in 0..<3 {
            let ly = cy - ht / 2 + 5 + (CGFloat(i) * S * 0.1 + h.t * S * 0.22).truncatingRemainder(dividingBy: ht - 10)
            c.fill(K.roundedRect(cx - w / 2 + 5, ly, w - 10, S * 0.05, 2), with: .color(Color.white.opacity(0.75)))
        }
    case .wateringCan:
        let cx = x + S * 0.55, cy = y - S * 0.25
        var can = c
        can.translateBy(x: cx, y: cy); can.rotate(by: .radians(-0.5))
        can.fill(K.roundedRect(-S * 0.13, -S * 0.11, S * 0.26, S * 0.2, S * 0.05), with: K.linear([(0, Color(hex: "#4ADE80")), (1, Color(hex: "#15803D"))], CGPoint(x: 0, y: -S * 0.12), CGPoint(x: 0, y: S * 0.1)))
        can.fill(K.polygon([CGPoint(x: -S * 0.12, y: -S * 0.02), CGPoint(x: -S * 0.34, y: -S * 0.08), CGPoint(x: -S * 0.34, y: -S * 0.03), CGPoint(x: -S * 0.12, y: S * 0.03)]), with: .color(Color(hex: "#16A34A")))
        for i in 0..<5 {
            let u = (h.t * 1.6 + CGFloat(i) / 5).truncatingRemainder(dividingBy: 1)
            c.fill(K.ellipse(cx - S * 0.34 - u * S * 0.06, cy - S * 0.02 + u * S * 0.55, 1.3, 2.6), with: .color(Color(.sRGB, red: 125 / 255, green: 195 / 255, blue: 1, opacity: 0.9 * (1 - u * 0.5))))
        }
    case .sunglasses:
        let cy = y - S * 0.02
        for sd: CGFloat in [-1, 1] {
            c.fill(K.roundedRect(x + sd * S * 0.21 - S * 0.14, cy - S * 0.09, S * 0.28, S * 0.18, S * 0.07), with: K.linear([(0, Color(hex: "#3B3F4A")), (1, Color(hex: "#0B0D12"))], CGPoint(x: 0, y: cy - S * 0.09), CGPoint(x: 0, y: cy + S * 0.1)))
            c.fill(K.polygon([CGPoint(x: x + sd * S * 0.21 - S * 0.09, y: cy - S * 0.06), CGPoint(x: x + sd * S * 0.21 - S * 0.02, y: cy - S * 0.06), CGPoint(x: x + sd * S * 0.21 - S * 0.08, y: cy + S * 0.04)]), with: .color(Color.white.opacity(0.35)))
        }
        var bridge = Path(); bridge.move(to: CGPoint(x: x - S * 0.07, y: cy - S * 0.03)); bridge.addQuadCurve(to: CGPoint(x: x + S * 0.07, y: cy - S * 0.03), control: CGPoint(x: x, y: cy - S * 0.07))
        c.stroke(bridge, with: .color(Color(hex: "#0B0D12")), lineWidth: 2)
    case .placard:
        let ev = h.event, col = RGB(hex: ev?.accent ?? BotState.working.hex), raise = h.raise
        let cx = x + S * 0.62, cy = y - S * (0.25 + 0.42 * raise) + sin(h.t * 6) * S * 0.02 * raise, w = S * 0.92, ht = S * 0.46
        c.fill(K.roundedRect(cx - 2, cy + ht * 0.3, 4, S * 0.8, 2), with: .color(Color(hex: "#92400E")))
        var p = c
        p.translateBy(x: cx, y: cy); p.rotate(by: .radians(sin(h.t * 3) * 0.05 * raise))
        p.fill(K.roundedRect(-w / 2 - 2, -ht / 2 - 2, w + 4, ht + 4, S * 0.12), with: .color(Color(hex: "#0B0D12")))
        p.fill(K.roundedRect(-w / 2, -ht / 2, w, ht, S * 0.1), with: K.linear([(0, col.mix(.white, 0.25).color()), (1, col.color())], CGPoint(x: 0, y: -ht / 2), CGPoint(x: 0, y: ht / 2)))
        p.fill(K.roundedRect(-w / 2 + 2, -ht / 2 + 2, w - 4, ht * 0.35, S * 0.08), with: .color(Color.white.opacity(0.22)))
        let ink: Color = col.luminance > 0.6 ? Color(hex: "#14161C") : .white
        drawSceneIcon(p, ev?.icon ?? "check", -w * 0.2, 0, ht * 0.62, ink)
        p.draw(Text(ev?.count.map(String.init) ?? "!").font(.system(size: ht * 0.6, weight: .heavy)).foregroundColor(ink), at: CGPoint(x: w * 0.2, y: ht * 0.04))
    case .envelope:
        let cx = x + S * 0.5, cy = y + S * 0.12 - S * 0.35 * h.raise, w = S * 0.42, ht = S * 0.28
        var e = c
        e.translateBy(x: cx, y: cy); e.rotate(by: .radians(-0.12 + sin(h.t * 5) * 0.05 * h.raise))
        e.fill(K.roundedRect(-w / 2, -ht / 2, w, ht, 3), with: K.linear([(0, .white), (1, Color(hex: "#E5E7EB"))], CGPoint(x: 0, y: -ht / 2), CGPoint(x: 0, y: ht / 2)))
        var flap = Path(); flap.move(to: CGPoint(x: -w / 2 + 2, y: -ht / 2 + 2)); flap.addLine(to: CGPoint(x: 0, y: ht * 0.08)); flap.addLine(to: CGPoint(x: w / 2 - 2, y: -ht / 2 + 2))
        e.stroke(flap, with: .color(Color.black.opacity(0.18)), lineWidth: 1)
        e.fill(K.circle(0, ht * 0.06, S * 0.05), with: .color(Color(hex: h.event?.accent ?? BotState.finished.hex)))
    case .stopwatch:
        let cx = x + S * 0.5, cy = y + S * 0.1 - S * 0.35 * h.raise, r = S * 0.16
        c.fill(K.roundedRect(cx - S * 0.04, cy - r - S * 0.07, S * 0.08, S * 0.06, 2), with: .color(Color(hex: "#CBD5E1")))
        c.fill(K.circle(cx, cy, r), with: K.linear([(0, Color(hex: "#F1F5F9")), (1, Color(hex: "#94A3B8"))], CGPoint(x: 0, y: cy - r), CGPoint(x: 0, y: cy + r)))
        c.fill(K.circle(cx, cy, r * 0.78), with: .color(.white))
        let ang = -CGFloat.pi / 2 + h.t * 2.4
        var hand = Path(); hand.move(to: CGPoint(x: cx, y: cy)); hand.addLine(to: CGPoint(x: cx + cos(ang) * r * 0.62, y: cy + sin(ang) * r * 0.62))
        c.stroke(hand, with: .color(Color(hex: BotState.dizzy.hex)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

// MARK: - Messages

/// An event a buddy brings to you, with a message and two answers.
struct SceneEvent: Equatable {
    let id: String
    let label: String
    /// Who it is from, in the card's header.
    let source: String
    /// `sun`, `check`, `pr` or `timer`: drawn by `drawSceneIcon`.
    let icon: String
    let accent: String
    var text: String
    var actions: [String]
    let emote: BotEmote
    var then: BotEmote? = nil
    var prop: HeldProp.Kind? = nil
    var count: Int? = nil

    static func == (a: SceneEvent, b: SceneEvent) -> Bool { a.id == b.id && a.text == b.text }
}

/// The message card open beside the buddy: its countdown pauses while
/// the pointer is on it.
@MainActor
@Observable
final class SceneCard {
    let event: SceneEvent
    /// Its height for its message, measured once: the text does not change.
    let height: CGFloat
    /// Seconds open: drives the opening and the typing.
    var age: CGFloat = 0
    /// The countdown, which waits while the pointer is on the card.
    var t: CGFloat = 0
    let life: CGFloat
    var hover = false
    /// The answer, `dismiss` for its ×; nil while it waits.
    var done: String?
    var closing: CGFloat = 0
    /// Where it is, in global points, eased after the buddy; set every frame.
    var frame: CGRect?
    /// Which side of the buddy it opened on, and where its tail points.
    var side: CGFloat = 1
    var tip: CGPoint = .zero

    var isClosed: Bool { closing >= 0.25 }
    /// How open it is, 0…1, overshooting a little as it opens.
    var openness: CGFloat {
        let open = Ease.back(min(1, age / 0.34)), shut = Ease.inOut(min(1, closing / 0.25))
        return max(0, open * (1 - shut))
    }

    init(event: SceneEvent, life: CGFloat = 7) { self.event = event; self.life = life; height = SceneCardView.height(for: event.text) }
}
