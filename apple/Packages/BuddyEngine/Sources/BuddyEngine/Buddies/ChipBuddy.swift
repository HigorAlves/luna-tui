import SwiftUI
import LunaDesign

/// Chip, a head-only robot: a rounded-square head, an antenna with a bulb,
/// two ear bolts, and a dark visor carrying LED eyes. Reference: `buddy` in
/// buddies.js and buddy-buddy.html.
struct ChipBuddy: BuddyDesign {
    let id = BuddyID.chip
    let themeSeed = ThemeSeed(key: "trimBottom", floor: 0.12)
    public let palette = [
        PaletteEntry(key: "top", label: "Shell light", hex: "#F4F6FA"),
        PaletteEntry(key: "bottom", label: "Shell shade", hex: "#AEB6C4"),
        PaletteEntry(key: "trimTop", label: "Trim light", hex: "#D3D8E2"),
        PaletteEntry(key: "trimBottom", label: "Trim shade", hex: "#8A93A5"),
        PaletteEntry(key: "visorTop", label: "Visor top", hex: "#0A0D13"),
        PaletteEntry(key: "visorBottom", label: "Visor bottom", hex: "#171C28"),
    ]
    let eyes = EyeMetrics(width: 0.25, height: 0.28, spacing: 0.35, pitch: 0)
    var fit: CGFloat { 0.86 }
    var centerOffsetY: CGFloat { 0.10 }
    var signatureEmotes: [BotEmote] { [.beep, .reboot] }

    private let hw: CGFloat = 1.00, hh: CGFloat = 0.86, degree: CGFloat = 4.6
    private let stalkH: CGFloat = 0.20, stalkW: CGFloat = 0.07, bulbR: CGFloat = 0.11
    private let boltP: CGFloat = 0.12, boltH: CGFloat = 0.36, boltY: CGFloat = 0.04, boltR: CGFloat = 0.05
    private let ledMix: CGFloat = 0.30, tintGain: CGFloat = 0.35, visorGlow: CGFloat = 0.35, eyeGlow: CGFloat = 0.28

    /// The antenna's bulb pulses once a state tints the body: a slow change
    /// of brightness, smooth at twenty frames a second.
    func restRate(R: CGFloat, tint: CGFloat) -> Double { tint > 0 ? 20 : 0 }

    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry {
        disc(R: R, morph: morph, hw: hw, hh: hh, degree: degree)
    }

    func take(_ emote: BotEmote) -> EmoteTake? {
        switch emote {
        case .beep:
            return EmoteTake(eye: .some(.wide), duration: 1.4) { b, _ in
                b.emitAt(.txt, count: 2, x: 0.15, y: -1.15, vx: 0.25, vy: -0.3, life: 1, spread: 0.4, text: "beep")
            }
        case .reboot:
            return EmoteTake(eye: .some(nil), duration: 2.4)
        case .annoyed:
            return EmoteTake { b, _ in b.emitAt(.zap, count: 2, x: 0, y: -1.15, vx: 0, vy: -0.25, life: 0.6, spread: 0.5) }
        default:
            return nil
        }
    }

    private struct Parts { let bolts: [Path]; let antenna: CGAffineTransform; let stalk: Path; let bulb: Path; let bulbY: CGFloat; let bulbR: CGFloat; let alpha: CGFloat }

    private func parts(_ f: BuddyFrame) -> Parts? {
        let R = f.R, hs = BuddyKit.hardware(R: R, morph: f.morph)
        guard hs > 0.01 else { return nil }
        let by0 = R * (boltY - boltH / 2), bh = R * boltH, bw = R * boltP * hs + R * 0.04
        let bolts = [-1.0, 1.0].map { sd -> Path in
            BuddyKit.roundedRect(sd > 0 ? f.rx - R * 0.04 : -f.rx + R * 0.04 - bw, by0, bw, bh, R * boltR)
        }
        let len = R * stalkH * hs, bulb = R * bulbR * hs, w = max(R * stalkW, 1), by = -len - bulb
        let tr = CGAffineTransform(translationX: 0, y: -f.ry).rotated(by: f.yaw * 0.3 + BuddyKit.wag(f.wave, 0.42))
        return Parts(bolts: bolts, antenna: tr, stalk: BuddyKit.roundedRect(-w / 2, -len, w, len + R * 0.08, w / 2),
                     bulb: BuddyKit.circle(0, by, bulb), bulbY: by, bulbR: bulb, alpha: BuddyKit.clamp(hs * 1.6, 0, 1))
    }

    func silhouette(_ f: BuddyFrame) -> Path {
        var s = f.path
        if let p = parts(f) {
            for b in p.bolts { s = s.union(b) }
            s = s.union(p.stalk.applying(p.antenna)).union(p.bulb.applying(p.antenna))
        }
        return s
    }

    func paint(_ ctx: GraphicsContext, _ f0: BuddyFrame) {
        var f = f0
        let R = f.R, t = f.time
        let led = f.stateColor.mix(.white, ledMix)

        // reboot: the screen goes dark, a line draws across, the eyes come back.
        let rb = f.playing(.reboot)
        if let rb {
            let eyes0 = f0.drawEyes
            f.drawEyes = { c, face in
                if rb.p < 0.35 { return }
                if rb.p < 0.55 {
                    let w = R * 1.2 * BuddyKit.smooth(0.35, 0.5, rb.p)
                    c.fill(Path(CGRect(x: -w / 2, y: face.cy - R * 0.015, width: w, height: max(1, R * 0.03))), with: .color(face.ink))
                    return
                }
                eyes0(c, face)
            }
        }

        BuddyKit.corona(ctx, f)
        if let p = parts(f) {
            let (trimTop, trimBottom) = BuddyKit.trim(f, f.palette["trimTop"], f.palette["trimBottom"])
            var c = ctx
            c.opacity *= p.alpha
            let by0 = R * (boltY - boltH / 2), bh = R * boltH
            for b in p.bolts {
                c.fill(b, with: BuddyKit.linear([(0, trimTop.color()), (1, trimBottom.color())], CGPoint(x: 0, y: by0), CGPoint(x: 0, y: by0 + bh)))
            }
            // the antenna answers: blinks on beep, goes pink for love, dark on reboot
            let active = BuddyKit.clamp(f.tint / 0.7, 0, 1)
            var k = BuddyKit.lerp(0.85, 0.55 + 0.45 * (0.5 + 0.5 * sin(t * 3.2)), active) * (f.state == .sleeping ? 0.5 : 1)
            var bulbLed = led
            if f.playing(.beep) != nil { k = (t * 12).truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0.2 }
            if f.playing(.love) != nil { bulbLed = RGB(hex: "#FF6B9A"); k = 0.7 + 0.3 * sin(t * 9) }
            if let rb { k = rb.p < 0.35 ? 0.1 : rb.p < 0.6 ? ((t * 10).truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0.2) : k }
            var a = c
            a.concatenate(p.antenna)
            a.fill(p.stalk, with: .color(trimBottom.color()))
            a.fill(BuddyKit.circle(0, p.bulbY, p.bulbR * 2.6),
                   with: BuddyKit.radial([(0, bulbLed.color(0.5 * k)), (1, bulbLed.color(0))], CGPoint(x: 0, y: p.bulbY), 0, p.bulbR * 2.6))
            a.fill(p.bulb, with: BuddyKit.radial([(0, bulbLed.mix(.white, 0.55 * k).color()), (1, bulbLed.mix(.black, 0.45 * (1 - k)).color())],
                                                     CGPoint(x: -p.bulbR * 0.3, y: p.bulbY - p.bulbR * 0.3), 0, p.bulbR))
        }
        BuddyKit.fillBody(ctx, f, f.palette["top"], f.palette["bottom"], gain: tintGain)
        let v = BuddyKit.screenRect(R: R, morph: f.morph, vw: 0.80, vh: 0.42, vy: -0.02, vr: 0.26, mvw: 0.74, mvh: 0.28, mvy: 0.26)
        BuddyKit.drawScreen(ctx, f, v, led: led, style: .init(top: f.palette["visorTop"].color(), bottom: f.palette["visorBottom"].color(),
                                                                   glow: visorGlow, eyeGlow: eyeGlow, travelX: 0.85, travelY: 0.56))
    }
}
