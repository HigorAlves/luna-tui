import Foundation
import CoreGraphics

/// An emote every buddy has: its eyes, its length, and how it moves the body.
struct SharedEmote {
    let eye: EyeShape
    /// Seconds.
    let duration: Double
    let motion: @MainActor (BotEngine, Double) -> Void
}

/// The shared emotes — `EMOTES` in docs/design/animations/buddies.js. Each is an
/// eye shape plus body motion and, for some, a particle. Buddies add their
/// own take through `BuddyDesign.take(_:)`.
public enum SharedEmotes: Sendable {

    private static func k(_ target: CGFloat, _ ms: CGFloat, _ ease: @escaping (CGFloat) -> CGFloat = Ease.out) -> TweenKey {
        TweenKey(target: target, duration: ms, ease: ease)
    }

    static func spec(_ emote: BotEmote) -> SharedEmote? {
        switch emote {
        case .love:
            return SharedEmote(eye: .heart, duration: 2.0) { b, d in
                let hold = CGFloat(d * 1000 - 600)
                b.anim(.blush, keys: [k(1, 300), k(1, hold, Ease.lin), k(0, 300, Ease.inOut)])
                b.emit(.heart, count: 4)
                b.anim(.tilt, keys: [k(0.1, 350, Ease.inOut), k(-0.1, 500, Ease.inOut), k(0.08, 500, Ease.inOut), k(0, 400, Ease.inOut)])
                b.anim(.sx, keys: [k(1.06, 110), k(1, 160), k(1.05, 110), k(1, 220)])
            }
        case .happy:
            return SharedEmote(eye: .happy, duration: 1.4) { b, _ in
                b.anim(.blush, keys: [k(0.6, 200), k(0.6, 600, Ease.lin), k(0, 500, Ease.inOut)])
                b.hop(2, height: 0.16)
            }
        case .laugh:
            return SharedEmote(eye: .happy, duration: 1.7) { b, _ in
                b.anim(.blush, keys: [k(0.5, 150), k(0.5, 1000, Ease.lin), k(0, 400, Ease.inOut)])
                b.hop(5, height: 0.07, ms: 90)
                b.anim(.tilt, keys: [k(-0.07, 120), k(0.07, 160, Ease.inOut), k(-0.05, 160, Ease.inOut), k(0.04, 160, Ease.inOut), k(0, 200)])
            }
        case .surprised:
            return SharedEmote(eye: .dot, duration: 1.4) { b, _ in
                b.anim(.oy, keys: [k(-0.3, 140), k(0, 380, Ease.back)])
                b.anim(.es, keys: [k(1.3, 120), k(1.3, 600, Ease.lin), k(1, 400, Ease.inOut)])
                b.anim(.sy, keys: [k(1.12, 120), k(1, 380, Ease.back)])
                b.anim(.sx, keys: [k(0.92, 120), k(1, 380, Ease.back)])
                b.emitAt(.bang, count: 1, x: 0.6, y: -0.8, vx: 0.05, vy: -0.2, life: 1)
            }
        case .proud:
            return SharedEmote(eye: .star, duration: 1.8) { b, d in
                let hold = CGFloat(d * 1000 - 700)
                b.emit(.star, count: 5)
                for p in [BotProp.sx, .sy] { b.anim(p, keys: [k(1.07, 300, Ease.back), k(1.07, hold, Ease.lin), k(1, 400, Ease.inOut)]) }
                b.anim(.pitch, keys: [k(0.28, 300), k(0.28, hold, Ease.lin), k(0, 400, Ease.inOut)])
                // The original lifted its chin with a tilt too; it still does.
                b.anim(.tilt, keys: [k(-0.14, 220), k(-0.14, hold, Ease.lin), k(0, 280, Ease.inOut)])
            }
        case .wink:
            return SharedEmote(eye: .wink, duration: 1.1) { b, _ in
                b.anim(.tilt, keys: [k(0.14, 180), k(0.14, 500, Ease.lin), k(0, 350, Ease.inOut)])
                b.emitAt(.spark, count: 1, x: 0.45, y: -0.35, vx: 0.15, vy: -0.2, life: 0.9)
            }
        case .yawn:
            return SharedEmote(eye: .tired, duration: 2.2) { b, _ in
                b.anim(.sy, keys: [k(1.12, 700, Ease.inOut), k(1.12, 500, Ease.lin), k(0.96, 350, Ease.inOut), k(1, 400)])
                b.anim(.sx, keys: [k(0.93, 700, Ease.inOut), k(0.93, 500, Ease.lin), k(1.03, 350, Ease.inOut), k(1, 400)])
                b.anim(.pitch, keys: [k(0.3, 700, Ease.inOut), k(0.3, 500, Ease.lin), k(0, 700, Ease.inOut)])
                b.anim(.open, keys: [k(0.35, 700, Ease.inOut), k(0.1, 500, Ease.lin), k(1, 500)])
            }
        case .sad:
            return SharedEmote(eye: .tired, duration: 2.2) { b, d in
                let hold = CGFloat(d * 1000 - 1000)
                b.anim(.oy, keys: [k(0.12, 500, Ease.inOut), k(0.12, hold, Ease.lin), k(0, 500, Ease.inOut)])
                b.anim(.pitch, keys: [k(-0.3, 500, Ease.inOut), k(-0.3, hold, Ease.lin), k(0, 500, Ease.inOut)])
                b.anim(.sy, keys: [k(0.95, 500, Ease.inOut), k(0.95, hold, Ease.lin), k(1, 500, Ease.inOut)])
                b.emitAt(.tear, count: 1, x: -0.3, y: -0.05, vx: 0, vy: 0.25, life: 1.2, grav: 0.9)
            }
        case .annoyed:
            return SharedEmote(eye: .line, duration: 1.5) { b, _ in
                b.anim(.ox, keys: [k(0.06, 60), k(-0.06, 80, Ease.inOut), k(0.05, 80, Ease.inOut), k(-0.04, 80, Ease.inOut), k(0, 90)])
                b.emitAt(.vein, count: 1, x: 0.6, y: -0.72, vx: 0, vy: 0, life: 1.2)
            }
        case .confused:
            return SharedEmote(eye: .dot, duration: 1.8) { b, d in
                b.anim(.tilt, keys: [k(-0.22, 300, Ease.back), k(-0.22, CGFloat(d * 1000 - 700), Ease.lin), k(0, 400, Ease.inOut)])
                b.anim(.yaw, keys: [k(0.35, 300, Ease.inOut), k(-0.35, 500, Ease.inOut), k(0, 500, Ease.inOut)])
                b.emitAt(.q, count: 1, x: 0.6, y: -0.85, vx: 0.05, vy: -0.15, life: 1.4)
            }
        case .dance:
            return SharedEmote(eye: .happy, duration: 2.4) { b, _ in
                var tilt: [TweenKey] = [], sway: [TweenKey] = []
                for i in 0..<6 { tilt.append(k(i % 2 == 1 ? -0.14 : 0.14, 200, Ease.inOut)); sway.append(k(i % 2 == 1 ? 0.06 : -0.06, 200, Ease.inOut)) }
                tilt.append(k(0, 200)); sway.append(k(0, 200))
                b.anim(.tilt, keys: tilt); b.anim(.ox, keys: sway); b.hop(6, height: 0.08, ms: 100)
                b.emitAt(.note, count: 3, x: 0.5, y: -0.6, vx: 0.15, vy: -0.3, life: 1.4, spread: 0.5)
            }
        default:
            return nil
        }
    }
}
