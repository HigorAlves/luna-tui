import SwiftUI
import LunaDesign

/// Memo, a paperclip assistant: a coated wire, big white eyes in front of it,
/// and eyebrows that carry most of its expression. It bends its wire into a
/// heart or a question mark. An original buddy, not Microsoft's Clippy.
/// Reference: `clip` in buddies.js.
public struct MemoBuddy: BuddyDesign, Sendable {
    let id = BuddyID.memo
    let themeSeed = ThemeSeed(key: "bottom")
    public let palette = [
        PaletteEntry(key: "top", label: "Wire light", hex: "#FF9A7A"),
        PaletteEntry(key: "bottom", label: "Wire shade", hex: "#E4553A"),
        PaletteEntry(key: "white", label: "Eye whites", hex: "#FFFFFF"),
        PaletteEntry(key: "ink", label: "Pupils", hex: "#1E1B2E"),
        PaletteEntry(key: "brow", label: "Eyebrows", hex: "#3A2A26"),
    ]
    let eyes = EyeMetrics(width: 0.12, height: 0.16, spacing: 0.30, pitch: 0.38)
    var fit: CGFloat { 0.9 }
    var centerOffsetY: CGFloat { 0.04 }
    var signatureEmotes: [BotEmote] { [.tap, .reshape] }

    private let sclera: CGFloat = 0.21, wire: CGFloat = 0.125, sx: CGFloat = 1.45, sy: CGFloat = 1.02

    /// The wire's top bends a little from side to side.
    func restRate(R: CGFloat, tint: CGFloat) -> Double {
        BuddyKit.restRate(speed: 0.03 * 1.3 * 0.6 * sy, R: R)
    }

    /// A scene can hold a shape: "heart", "q", or "line" — a straight wire, before it bends into a clip.
    public static let poseFlag = "pose"

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: 0.52, hh: 0.98, degree: 4)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .tap:
            return EmoteTake(eye: .some(.wide), duration: 1.3) { b, _ in
                b.anim(.tilt, keys: [TweenKey(target: 0.2, duration: 90, ease: Ease.out), TweenKey(target: 0, duration: 110, ease: Ease.out),
                                     TweenKey(target: 0.2, duration: 90, ease: Ease.out), TweenKey(target: 0, duration: 160, ease: Ease.back)])
                b.emitAt(.txt, count: 2, x: 0.6, y: -0.55, vx: 0.25, vy: -0.2, life: 0.9, spread: 0.3, text: "tap")
            }
        case .reshape:
            return EmoteTake(eye: .some(.dot), duration: 2.2)
        default:
            return nil
        }
    }

    // MARK: The wire

    /// The wire's centre line in units of R — the gem clip, a question mark, a
    /// heart — with the same point count, so one bends into another.
    private struct Lines { let clip: [CGPoint]; let q: [CGPoint]; let heart: [CGPoint]; let line: [CGPoint] }

    private enum Seg { case line(CGFloat, CGFloat, CGFloat, CGFloat); case arc(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) }

    private static func sample(_ segs: [Seg], shiftY: CGFloat, n: Int = 180) -> [CGPoint] {
        var pts: [CGPoint] = []
        for s in segs {
            switch s {
            case let .line(x0, y0, x1, y1):
                for i in 0...20 { let k = CGFloat(i) / 20; pts.append(CGPoint(x: x0 + (x1 - x0) * k, y: y0 + (y1 - y0) * k + shiftY)) }
            case let .arc(cx, cy, r, a0, a1):
                for i in 0...40 { let a = a0 + (a1 - a0) * CGFloat(i) / 40; pts.append(CGPoint(x: cx + cos(a) * r, y: cy + sin(a) * r + shiftY)) }
            }
        }
        var len: [CGFloat] = [0]
        for i in 1..<pts.count { len.append(len[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
        let total = len.last!
        var out: [CGPoint] = [], j = 0
        for i in 0..<n {
            let d = CGFloat(i) / CGFloat(n - 1) * total
            while j < len.count - 2 && len[j + 1] < d { j += 1 }
            let k = (d - len[j]) / max(1e-6, len[j + 1] - len[j])
            out.append(CGPoint(x: pts[j].x + (pts[j + 1].x - pts[j].x) * k, y: pts[j].y + (pts[j + 1].y - pts[j].y) * k))
        }
        return out
    }

    private static let lines: Lines = {
        let clip = sample([.line(-0.12, -0.25, -0.12, 0.45), .arc(0.025, 0.45, 0.145, .pi, 0), .line(0.17, 0.45, 0.17, -0.62),
                           .arc(-0.07, -0.62, 0.24, 0, -.pi), .line(-0.31, -0.62, -0.31, 0.72), .arc(0, 0.72, 0.31, .pi, 0),
                           .line(0.31, 0.72, 0.31, -0.4)], shiftY: -0.085)
        let q = sample([.arc(0, -0.42, 0.34, .pi, .pi * 2.25), .line(0.24, -0.18, 0.02, 0.12), .line(0.02, 0.12, 0.02, 0.5),
                        .arc(0.02, 0.62, 0.11, -.pi / 2, .pi * 1.5)], shiftY: -0.05)
        func hp(_ t: CGFloat) -> CGPoint {
            CGPoint(x: 0.032 * 16 * pow(sin(t), 3), y: -0.032 * (13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)))
        }
        var hsegs: [Seg] = [.line(0, -0.3, 0, -0.3)]
        for i in 0..<60 {
            let a = hp(CGFloat(i) / 60 * .pi * 2), b = hp(CGFloat(i + 1) / 60 * .pi * 2)
            hsegs.append(.line(a.x, a.y, b.x, b.y))
        }
        return Lines(clip: clip, q: q, heart: sample(hsegs, shiftY: 0.05), line: sample([.line(0, -0.95, 0, 0.95)], shiftY: -0.02))
    }()

    /// The wire this frame, in points: the clip bent towards a shape for an emote, its top bending as it waves.
    private func wirePoints(_ f: BuddyFrame) -> [CGPoint] {
        let R = f.R, mem = f.memory
        var want: String? = nil
        if f.playing(.love) != nil { want = "heart" } else if f.playing(.reshape) != nil { want = "q" } else if let p = mem.flags[Self.poseFlag] { want = p }
        if let want { mem.flags["poseName"] = want }
        let k = mem.eased("poseK", want != nil ? 1 : 0, rate: 0.1)
        let to = switch mem.flags["poseName"] { case "heart": Self.lines.heart; case "line": Self.lines.line; default: Self.lines.q }
        let wv = BuddyKit.wag(f.wave, 0.7) + sin(f.time * 1.3) * 0.03
        return zip(Self.lines.clip, to).map { a, b in
            var px = a.x + (b.x - a.x) * k
            let py = a.y + (b.y - a.y) * k
            if py < 0 { px += wv * (-py) * 0.6 }   // the top bends; the foot stays put
            return CGPoint(x: px * R * sx, y: py * R * sy)
        }
    }

    private func line(_ pts: [CGPoint]) -> Path { var p = Path(); p.addLines(pts); return p }

    private func eyesAt(_ f: BuddyFrame, cy: CGFloat) -> [(sd: CGFloat, x: CGFloat, y: CGFloat, fx: CGFloat)] {
        let tx = f.R * 0.7, ty = f.R * 0.9
        return [-1.0, 1.0].compactMap { (sd: CGFloat) in
            let yaw = sd * eyes.spacing + f.yaw, pitch = eyes.pitch + f.pitch, cp = cos(pitch)
            guard cos(yaw) * cp > 0.04 else { return nil }
            return (sd, sin(yaw) * cp * tx, cy - sin(pitch) * ty, max(0.18, cos(yaw)))
        }
    }

    /// Eyebrows: [left lift, left tilt, right lift, right tilt] — up, furrowed, sad, quizzical, happy.
    private func browPose(_ f: BuddyFrame) -> [CGFloat] {
        if f.playing(.surprised, .reshape, .tap) != nil { return [0.11, -0.05, 0.11, -0.05] }
        if f.playing(.annoyed) != nil || f.state == .error { return [-0.03, 0.45, -0.03, 0.45] }
        if f.playing(.sad) != nil || f.state == .ratelimit { return [0.03, -0.42, 0.03, -0.42] }
        if f.playing(.confused) != nil || f.state == .question || f.state == .thinking { return [0.13, -0.15, -0.02, 0.22] }
        if f.playing(.happy, .laugh, .love, .proud, .dance, .wink) != nil { return [0.06, -0.12, 0.06, -0.12] }
        return [0, 0.06, 0, 0.06]
    }

    /// A wire has holes: the ring goes round the clip as a whole, and its eyes.
    func silhouette(_ f: BuddyFrame) -> Path {
        let pts = wirePoints(f), R = f.R, sr = R * sclera
        var s = BuddyKit.polygon(pts).union(line(pts).strokedPath(StrokeStyle(lineWidth: R * wire, lineCap: .round, lineJoin: .round)))
        for e in eyesAt(f, cy: 0) { s = s.union(BuddyKit.ellipse(e.x, e.y, sr * e.fx, sr * 1.15)) }
        return f.path.union(s)
    }

    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame) {
        let R = f.R, m = f.morph, pts = wirePoints(f), keep = 1 - BuddyKit.smooth(0.15, 0.55, m)
        let top = f.taskColor.map { $0.mix(.white, 0.3) } ?? f.palette["top"]
        let bottom = f.taskColor.map { $0.mix(.black, 0.18) } ?? f.palette["bottom"]
        BuddyKit.corona(ctx, f)
        // the mailbox: the wire gives way to a filled body
        if m > 0.01 {
            var c = ctx
            c.opacity *= BuddyKit.smooth(0.25, 0.65, m)
            BuddyKit.fillBody(c, f, top, bottom, gain: 0)
        }
        if keep > 0.01 {
            var c = ctx
            c.opacity *= keep
            let w = R * wire, wireLine = line(pts)
            c.stroke(wireLine, with: .color(bottom.mix(.black, 0.35).color()), style: StrokeStyle(lineWidth: w + max(1, R * 0.025), lineCap: .round, lineJoin: .round))
            c.stroke(wireLine, with: BuddyKit.linear([(0, top.color()), (1, bottom.color())], CGPoint(x: -R, y: -R), CGPoint(x: R, y: R)),
                     style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            var shine = c
            shine.translateBy(x: -w * 0.18, y: -w * 0.18)
            shine.stroke(wireLine, with: .color(Color.white.opacity(0.45)), style: StrokeStyle(lineWidth: w * 0.28, lineCap: .round, lineJoin: .round))
        }
        // big eyes in front of the wire, eyebrows above them
        let cy = BuddyKit.lerp(0, f.ry * 0.14, m)
        let face = Face(cy: cy, tx: R * 0.7, ty: R * 0.9, ink: f.palette["ink"].color())
        let sr = R * sclera, white = f.palette["white"]
        let spots = eyesAt(f, cy: cy)
        for e in spots {
            var c = ctx
            c.translateBy(x: e.x, y: e.y); c.scaleBy(x: e.fx, y: 1)
            let ball = BuddyKit.ellipse(0, 0, sr, sr * 1.15)
            c.fill(ball, with: BuddyKit.linear([(0, white.color()), (1, white.mix(RGB(hex: "#C9CEDA"), 0.6).color())], CGPoint(x: 0, y: -sr), CGPoint(x: 0, y: sr)))
            c.stroke(ball, with: .color(f.palette["ink"].color(0.85)), lineWidth: max(0.8, R * 0.025))
        }
        if f.blush > 0.05 {
            for e in spots { ctx.fill(BuddyKit.ellipse(e.x, e.y + sr * 1.35, sr * 0.55, sr * 0.22), with: .color(Color(.sRGB, red: 1, green: 120 / 255, blue: 150 / 255, opacity: 0.5 * f.blush))) }
        }
        f.drawEyes(ctx, face)
        if keep > 0.02 && R > 7 {
            let pose = browPose(f)
            for e in spots {
                let i = e.sd < 0 ? 0 : 2
                let lift = f.memory.eased("bl\(i)", pose[i], rate: 0.18), tilt = f.memory.eased("bt\(i)", pose[i + 1], rate: 0.18)
                var c = ctx
                c.opacity *= keep
                c.translateBy(x: e.x, y: e.y - sr * 1.35 - lift * R); c.rotate(by: .radians(-e.sd * tilt)); c.scaleBy(x: e.fx, y: 1)
                var brow = Path()
                brow.move(to: CGPoint(x: -sr * 0.95, y: sr * 0.12))
                brow.addQuadCurve(to: CGPoint(x: sr * 0.95, y: sr * 0.12), control: CGPoint(x: 0, y: -sr * 0.36))
                c.stroke(brow, with: .color(f.palette["brow"].color()), style: StrokeStyle(lineWidth: R * 0.09, lineCap: .round))
            }
        }
    }
}
