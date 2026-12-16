import SwiftUI
import LunaDesign

/// Pixel, a small CRT terminal: a larger screen with scanlines and a prompt,
/// squared-off phosphor eyes. Reference: `terminal` in buddies.js.
struct PixelBuddy: BuddyDesign {
    let id = BuddyID.pixel
    let themeSeed = ThemeSeed(key: "phosphor")
    public let palette = [
        PaletteEntry(key: "top", label: "Case light", hex: "#EFE8D8"),
        PaletteEntry(key: "bottom", label: "Case shade", hex: "#BFB59E"),
        PaletteEntry(key: "screenTop", label: "Screen top", hex: "#06110B"),
        PaletteEntry(key: "screenBottom", label: "Screen bottom", hex: "#0D2217"),
        PaletteEntry(key: "phosphor", label: "Phosphor", hex: "#7CFFB2"),
    ]
    let eyes = EyeMetrics(width: 0.24, height: 0.28, spacing: 0.34, pitch: 0)
    var fit: CGFloat { 0.92 }
    var centerOffsetY: CGFloat { -0.08 }
    var signatureEmotes: [BotEmote] { [.type, .crash] }

    private let hw: CGFloat = 1.06, hh: CGFloat = 0.88, degree: CGFloat = 6.5
    private let scan: CGFloat = 0.085, ledMix: CGFloat = 0.12, tintGain: CGFloat = 0.15, glow: CGFloat = 0.5

    /// The caret blinks twice a second while busy. Twenty frames a second
    /// land five on each half of the blink, so it stays even.
    func restRate(R: CGFloat, tint: CGFloat) -> Double { tint > 0.3 ? 20 : 0 }

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: hw, hh: hh, degree: degree)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .type:
            return EmoteTake(eye: .some(.pill), duration: 2.2)
        case .crash:
            return EmoteTake(eye: .some(nil), duration: 2.6) { b, _ in
                b.anim(.ox, keys: [TweenKey(target: 0.04, duration: 50, ease: Ease.lin), TweenKey(target: -0.04, duration: 50, ease: Ease.lin),
                                   TweenKey(target: 0.02, duration: 50, ease: Ease.lin), TweenKey(target: 0, duration: 60, ease: Ease.out)])
            }
        default:
            return nil
        }
    }

    /// The stand: a neck and a foot under the case.
    private func stand(_ f: BuddyFrame) -> (neck: Path, foot: Path, alpha: CGFloat)? {
        let R = f.R, hs = BuddyKit.hardware(R: R, morph: f.morph)
        guard hs > 0.01 else { return nil }
        return (Path(CGRect(x: -R * 0.18, y: f.ry - R * 0.06, width: R * 0.36, height: R * 0.20)),
                BuddyKit.roundedRect(-R * 0.50, f.ry + R * 0.10, R * 1.0, R * 0.12, R * 0.05),
                BuddyKit.clamp(hs * 1.6, 0, 1))
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        guard let s = stand(f) else { return f.path }
        return f.path.union(s.neck).union(s.foot)
    }

    func paint(_ ctx: GraphicsContext, _ f0: BuddyFrame) {
        var f = f0
        let R = f.R, m = f.morph, t = f.time
        // Idle is the terminal's own phosphor green; any working state takes over the colour.
        let led = f.palette["phosphor"].mix(f.stateColor, BuddyKit.clamp(f.tint / 0.3, 0, 1)).mix(.white, ledMix)
        BuddyKit.corona(ctx, f)
        if let s = stand(f) {
            let (top, bottom) = BuddyKit.trim(f, f.palette["top"], f.palette["bottom"])
            var c = ctx
            c.opacity *= s.alpha
            c.fill(s.neck, with: .color(bottom.color()))
            c.fill(s.foot, with: .color(top.mix(bottom, 0.6).color()))
        }
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: tintGain)

        // crash: a blue screen and a sad face, then back to the prompt.
        let blue = (f.playing(.crash)?.p ?? 1) < 0.8
        if blue {
            f.drawEyes = { c, face in
                c.draw(Text(":(").font(.system(size: R * 0.42, weight: .bold)).foregroundColor(.white), at: CGPoint(x: 0, y: face.cy))
            }
        }
        let typing = f.playing(.type)
        let busy = f.tint > 0.3
        let v = BuddyKit.screenRect(R: R, morph: m, vw: 0.86, vh: 0.60, vy: -0.05, vr: 0.14, mvw: 0.74, mvh: 0.28, mvy: 0.26)
        let style = BuddyKit.ScreenStyle(top: blue ? Color(hex: "#1D4ED8") : f.palette["screenTop"].color(),
                                             bottom: blue ? Color(hex: "#1E3A8A") : f.palette["screenBottom"].color(),
                                             glow: blue ? 0 : glow, glowColor: led, eyeGlow: 0.3,
                                             travelX: 0.80, travelY: 0.62, scan: scan, square: true)
        BuddyKit.drawScreen(ctx, f, v, led: blue ? .white : led, style: style) { c, v in
            guard R >= 12, m <= 0.3, !blue else { return }
            var p = c
            p.opacity *= (1 - m / 0.3) * 0.9
            let ink = led.color(), x0 = v.x + R * 0.13, y0 = v.y + v.h - R * 0.15
            var caret = Path()
            caret.move(to: CGPoint(x: x0, y: y0 - R * 0.06)); caret.addLine(to: CGPoint(x: x0 + R * 0.07, y: y0)); caret.addLine(to: CGPoint(x: x0, y: y0 + R * 0.06))
            p.stroke(caret, with: .color(ink), style: StrokeStyle(lineWidth: R * 0.04, lineCap: .square))
            // type: buddies appear one by one after the prompt
            let typed = typing.map { min(8, Int($0.p * 11)) } ?? 0
            for i in 0..<typed { p.fill(Path(CGRect(x: x0 + R * 0.14 + CGFloat(i) * R * 0.11, y: y0 - R * 0.05, width: R * 0.08, height: R * 0.1)), with: .color(ink)) }
            let cx0 = x0 + R * 0.14 + CGFloat(typed) * R * 0.11
            if !busy || typing != nil || (t * 2).truncatingRemainder(dividingBy: 1) < 0.5 {
                let tall = busy || typing != nil
                p.fill(Path(CGRect(x: cx0, y: tall ? y0 - R * 0.06 : y0 + R * 0.03, width: R * 0.09, height: tall ? R * 0.12 : R * 0.03)), with: .color(ink))
            }
        }
        if R > 9 && m < 0.3 {
            var c = ctx
            c.opacity *= 1 - m / 0.3
            c.fill(BuddyKit.circle(f.rx * 0.80, f.ry * 0.80, max(0.7, R * 0.035)), with: .color(led.color()))
        }
    }
}
