import SwiftUI
import LunaDesign
import BuddyEngine

/// Every scene, ported from scenes.js: five every buddy plays in its own
/// way, two of each buddy's own on the desktop, small things it is
/// caught doing in the island, and the four that bring a message.
@MainActor
enum SceneLibrary {
    typealias Def = SceneDefinition

    /// Every desktop scene a buddy can play: the shared ones, then its own.
    static func desktop(for id: BuddyID) -> [Def] { shared + signatureDesktop(id) }

    /// The small things a buddy does inside the island, where it already is.
    static func island(for id: BuddyID) -> [Def] { idle + [signatureIsland(id)] }

    /// An island scene as a visit of its own: out into the island, the scene, home.
    static func visit(_ s: Def) -> Def {
        Def(id: s.id, label: s.label) { a, st, d in
            try await a.exit(to: st)
            try await s.run(a, st, d)
            try await a.home(from: st)
        }
    }

    /// Island idle life: in once, then one small thing after another until stopped.
    static let idleLife = Def(id: "life", label: "Idle life") { a, st, d in
        try await a.exit(to: st)
        while true {
            let pool = island(for: a.buddy), s = pool.randomElement()!, L = st.floorLedge(near: CGPoint(x: a.x, y: a.y))
            try await a.go(to: CGPoint(x: .random(in: L.x0 + 40...max(L.x0 + 41, L.x1 - 40)), y: a.stand(on: L.y)))
            try await s.run(a, st, d)
            try await a.wait(.random(in: 0.8...1.6))
        }
    }

    // MARK: Helpers

    /// A random spot on a surface, as the centre of a buddy standing there.
    static func spot(_ a: SceneActor, on L: Ledge, margin m: CGFloat) -> CGPoint {
        let lo = L.x0 + m, hi = max(lo, L.x1 - m)
        return CGPoint(x: .random(in: lo...hi), y: a.stand(on: L.y))
    }

    /// Where a buddy would stand under a point, or the point itself for one that flies.
    static func reach(_ a: SceneActor, _ st: any SceneStage, _ p: CGPoint) -> CGPoint {
        a.style == .hop ? CGPoint(x: p.x, y: a.stand(on: st.ground(x: p.x, from: p.y))) : p
    }

    static func waitFor(_ a: SceneActor, _ seconds: CGFloat, _ each: (CGFloat) -> Void) async throws {
        var t: CGFloat = 0
        while t < seconds { t += try await a.step(); each(min(1, t / seconds)) }
    }

    /// Up from below the bottom edge of the area it is in.
    static func rise(_ a: SceneActor, _ st: any SceneStage, _ d: SceneDirector, duration T: CGFloat = 4, stars: Bool = true, emote: BotEmote = .shine) async throws {
        let B = st.area(at: CGPoint(x: a.x, y: a.y))
        try await waitFor(a, 0.35) { a.alpha = 1 - $0 }
        a.x = .random(in: B.minX + B.width * 0.3...B.minX + B.width * 0.7); a.y = B.maxY + a.size * 0.9; a.alpha = 1
        if stars { d.add(TwinklesProp(CGRect(x: B.minX, y: B.minY, width: B.width, height: B.height * 0.55), count: 16, life: T + 2.5)) }
        let y0 = a.y, y1 = B.minY + B.height * (st.kind == .island ? 0.55 : 0.42)
        try await waitFor(a, T) { a.y = y0 + (y1 - y0) * Ease.out($0) }
        a.emote(emote)
    }

    /// Chases a moving target for a while, a short step at a time. True when caught.
    static func chase(_ a: SceneActor, _ st: any SceneStage, target: () -> CGPoint?, for duration: Double, near: CGFloat) async throws -> Bool {
        let start = a.clock.now
        while a.clock.now - start < duration {
            guard let p = target() else { break }
            let dist = hypot(p.x - a.x, p.y - a.y)
            if dist < near { return true }
            let k = min(1, (a.style == .hop ? 110 : 120) / dist)
            var q = CGPoint(x: a.x + (p.x - a.x) * k, y: a.y + (p.y - a.y) * k)
            if a.style == .hop { q.y = a.stand(on: st.ground(x: q.x, from: min(p.y, q.y) - a.size)) }
            try await a.go(to: q, speed: 300)
            _ = try await a.step()
        }
        return false
    }

    private static func pitchNod(_ a: SceneActor, _ amount: CGFloat, _ down: CGFloat = 120, _ up: CGFloat = 200) {
        a.engine.anim(.pitch, keys: [TweenKey(target: amount, duration: down, ease: Ease.out), TweenKey(target: 0, duration: up, ease: Ease.out)])
    }

    private static func say(_ a: SceneActor, _ text: String, life: Double = 1.3, y: CGFloat = -0.8) {
        a.engine.emitAt(.txt, count: 1, x: 0.6, y: y, vx: 0.1, vy: -0.2, life: life, spread: 0, text: text)
    }

    // MARK: Shared

    static let shared: [Def] = [
        Def(id: "peek", label: "Peek") { a, st, _ in
            let L = st.ledge(), p = spot(a, on: L, margin: a.size * 0.6)
            try await a.exit(to: st); try await a.go(to: p)
            a.behind = st.window(L.window)
            try await a.glide(to: CGPoint(x: p.x, y: L.y + a.size * 0.8), speed: 220, arcs: false, tilts: false)   // ducks behind
            try await a.wait(0.8); a.look = { st.pointer() }
            try await a.glide(to: CGPoint(x: p.x, y: L.y - a.size * 0.08), speed: 90, arcs: false, tilts: false)  // peeks over the edge
            a.emote(.wink); try await a.wait(1.3)
            try await a.glide(to: CGPoint(x: p.x, y: L.y + a.size * 0.8), speed: 500, arcs: false, tilts: false)  // hides
            try await a.wait(0.5)
            try await a.glide(to: p, speed: 420, arcs: false, tilts: false); a.behind = nil; a.land(1)
            a.emote(.laugh); try await a.wait(1.2); a.look = nil
            try await a.home(from: st)
        },
        Def(id: "nap", label: "Nap") { a, st, _ in
            let L = st.ledge(), p = spot(a, on: L, margin: a.size * 0.6)
            try await a.exit(to: st); try await a.go(to: p)
            a.engine.setState(.sleeping); try await a.wait(4)
            a.engine.setState(.idle); a.emote(.surprised); try await a.wait(0.9)
            a.emote(.yawn); try await a.wait(2)
            try await a.home(from: st)
        },
        Def(id: "chase", label: "Chase the pointer") { a, st, _ in
            try await a.exit(to: st); a.look = { st.pointer() }
            let caught = try await chase(a, st, target: {
                let c = st.pointer()
                return a.style == .hop ? CGPoint(x: c.x, y: a.stand(on: st.ground(x: c.x, from: c.y))) : CGPoint(x: c.x, y: c.y + a.size * 0.3)
            }, for: 6, near: a.size * 0.7)
            a.emote(caught ? .happy : .yawn); try await a.wait(caught ? 1.3 : 2)
            a.look = nil; try await a.home(from: st)
        },
        Def(id: "dock", label: "Dock trampoline") { a, st, _ in
            let D = st.dockLedge(), p = spot(a, on: D, margin: a.size)
            try await a.exit(to: st); try await a.go(to: p)
            for h: CGFloat in [1, 1.2, 1.7] { try await a.bounce(h) }
            a.emote(.laugh); try await a.wait(1.4)
            try await a.home(from: st)
        },
        Def(id: "visit", label: "Visit the other display") { a, st, _ in
            try await a.exit(to: st)
            let here = st.area(at: CGPoint(x: a.x, y: a.y)), p = st.randomPoint(in: st.otherArea(than: here))
            try await a.go(to: reach(a, st, p))
            a.look(at: CGPoint(x: a.x - 300, y: a.y)); try await a.wait(0.8)
            a.look(at: CGPoint(x: a.x + 300, y: a.y)); try await a.wait(0.8); a.look = nil
            a.engine.wave(); a.emote(.happy); try await a.wait(1.5)
            try await a.home(from: st)
        },
    ]

    // MARK: Island idle life

    static let idle: [Def] = [
        Def(id: "read", label: "Read") { a, _, d in
            d.hold(.book); a.look(at: CGPoint(x: a.x, y: a.y + 200)); try await a.wait(5.5)
            d.hold(nil); a.look = nil; a.emote(.happy); try await a.wait(1)
        },
        Def(id: "juggle", label: "Juggle") { a, _, d in
            d.hold(.juggle); a.look(at: CGPoint(x: a.x, y: a.y - 300)); try await a.wait(4.5)
            d.hold(nil); a.look = nil; a.emote(.proud); try await a.wait(1.4)
        },
        Def(id: "sweep", label: "Sweep") { a, st, d in
            d.hold(.broom)
            let L = st.floorLedge(near: CGPoint(x: a.x, y: a.y))
            for dx: CGFloat in [-70, 70, -40] {
                try await a.go(to: CGPoint(x: min(max(a.x + dx, L.x0), L.x1), y: a.y), speed: 70, glide: true)
                d.add(PuffProp(at: CGPoint(x: a.x + a.size * 0.6, y: L.y - 4))); d.add(PuffProp(at: CGPoint(x: a.x + a.size * 0.5, y: L.y - 6)))
            }
            d.hold(nil); a.emote(.proud); try await a.wait(1.2)
        },
    ]

    // MARK: Each buddy's own

    static func signatureDesktop(_ id: BuddyID) -> [Def] {
        switch id {
        case .luna: [moonrise, stargaze]
        case .chip: [polish, scan]
        case .wisp: [haunt, boo]
        case .miso: [knock, yarn]
        case .sol: [sunrise, roll]
        case .hoot: [perch, swoop]
        case .ember: [marshmallow, sparks]
        case .sprout: [rain, sunbathe]
        case .pixel: [hack, screensaver]
        case .kai: [coffee, gust]
        case .memo: [tip, paper]
        case .bruk: [march, campfire]
        }
    }

    static func signatureIsland(_ id: BuddyID) -> Def {
        switch id {
        case .luna: countStars
        case .chip: defrag
        case .wisp: candle
        case .miso: toyMouse
        case .sol: sunglasses
        case .hoot: nightWatch
        case .ember: toast
        case .sprout: water
        case .pixel: matrix
        case .kai: phone
        case .memo: shapes
        case .bruk: pushups
        }
    }

    // Bruk

    static let march = Def(id: "march", label: "March") { a, st, d in
        let L = st.longestLedge(), legs = 4
        try await a.exit(to: st); try await a.go(to: CGPoint(x: L.x0 + a.size * 0.5, y: a.stand(on: L.y)))
        for i in 1...legs {
            let x = L.x0 + (L.x1 - L.x0) * CGFloat(i) / CGFloat(legs) - (i == legs ? a.size * 0.5 : 0)
            try await a.go(to: CGPoint(x: x, y: a.stand(on: L.y)), speed: 90)
            d.add(PuffProp(at: CGPoint(x: a.x - a.size * 0.3, y: L.y - 4)))
        }
        a.emote(.proud); try await a.wait(1.2); try await a.home(from: st)
    }
    static let campfire = Def(id: "campfire", label: "Campfire") { a, st, d in
        let F = st.floorLedge(near: CGPoint(x: a.x, y: a.y))
        let fire = d.add(CampfireProp(at: CGPoint(x: F.x0 + a.size * 1.2, y: F.y), size: a.size))
        try await a.exit(to: st); try await a.go(to: CGPoint(x: fire.x + a.size * 0.9, y: a.stand(on: F.y)))
        a.look(at: CGPoint(x: fire.x, y: fire.y - a.size * 0.2))
        a.engine.anim(.sy, keys: [TweenKey(target: 0.9, duration: 300, ease: Ease.out)]); try await a.wait(3)
        a.emote(.happy); try await a.wait(1.2)
        a.engine.anim(.sy, keys: [TweenKey(target: 1, duration: 300, ease: Ease.out)]); fire.dead = true; a.look = nil
        try await a.home(from: st)
    }
    static let pushups = Def(id: "pushups", label: "Push-ups") { a, st, d in
        for _ in 0..<4 {
            a.engine.anim(.sy, keys: [TweenKey(target: 0.72, duration: 250, ease: Ease.inOut), TweenKey(target: 1, duration: 250, ease: Ease.inOut)])
            a.engine.anim(.sx, keys: [TweenKey(target: 1.14, duration: 250, ease: Ease.inOut), TweenKey(target: 1, duration: 250, ease: Ease.inOut)])
            try await a.wait(0.5); try await a.bounce(0.1)
        }
        a.emote(.flex); try await a.wait(1.8)
    }

    // Luna

    static let moonrise = Def(id: "moonrise", label: "Moonrise") { a, st, d in
        try await a.exit(to: st); try await rise(a, st, d, duration: 4.2); try await a.wait(2); try await a.home(from: st)
    }
    static let stargaze = Def(id: "stargaze", label: "Stargaze") { a, st, d in
        let L = st.ledge(), p = spot(a, on: L, margin: a.size)
        try await a.exit(to: st); try await a.go(to: p)
        d.hold(.telescope); a.look(at: CGPoint(x: a.x + 400, y: a.y - 400)); try await a.wait(1.6)
        let B = st.area(at: CGPoint(x: a.x, y: a.y))
        d.add(ShootingStarProp(from: CGPoint(x: B.minX + B.width * 0.15, y: B.minY + 30), to: CGPoint(x: B.minX + B.width * 0.75, y: B.minY + B.height * 0.3), duration: 1.1))
        try await a.wait(0.6); a.emote(.surprised); try await a.wait(1.1); a.emote(.love); try await a.wait(1.8)
        d.hold(nil); a.look = nil; try await a.home(from: st)
    }
    static let countStars = Def(id: "stars", label: "Count stars") { a, st, d in
        let c = d.add(CountStarsProp(st.area(at: CGPoint(x: a.x, y: a.y)), count: 6, every: 0.7))
        var seen = 0
        try await waitFor(a, 5) { _ in
            if c.stars.count > seen { seen = c.stars.count; a.look(at: c.stars[seen - 1]); pitchNod(a, -0.2) }
        }
        a.look = nil; a.emote(.happy); try await a.wait(1.2); c.dead = true
    }

    // Chip

    static let polish = Def(id: "polish", label: "Polish a window") { a, st, d in
        let L = st.longestLedge(), x0 = L.x0 + a.size * 0.6, x1 = min(L.x1 - a.size * 0.6, x0 + 300)
        try await a.exit(to: st); try await a.go(to: CGPoint(x: x0, y: a.stand(on: L.y)))
        d.hold(.cloth); a.look(at: CGPoint(x: a.x + 100, y: a.y + 120))
        var spark: CGFloat = 0, last: CGFloat = 0
        try await waitFor(a, 2.6) { k in
            a.x = x0 + (x1 - x0) * Ease.inOut(k)
            spark -= (k - last) * 2.6; last = k
            if spark <= 0 { d.add(SparkleProp(at: CGPoint(x: a.x - a.size * 0.3, y: L.y - 3))); spark = 0.1 }
        }
        d.hold(nil); a.look = nil; a.emote(.proud); try await a.wait(1.2); try await a.home(from: st)
    }
    static let scan = Def(id: "scan", label: "Scan the screen") { a, st, d in
        try await a.exit(to: st)
        let B = st.area(at: CGPoint(x: a.x, y: a.y))
        try await a.go(to: CGPoint(x: B.midX, y: B.minY + min(110, B.height * 0.3)))
        a.look(at: CGPoint(x: a.x, y: a.y + 500)); d.add(ScanLineProp(B, duration: 2.6, color: RGB(hex: "#7CC4FF"))); try await a.wait(2.8)
        a.look = nil; a.emote(.beep); try await a.wait(1.4); try await a.home(from: st)
    }
    static let defrag = Def(id: "defrag", label: "Defrag") { a, _, d in
        let b = d.add(BlocksProp(at: CGPoint(x: a.x + a.size * 0.7, y: a.y - a.size * 0.4)))
        a.look(at: CGPoint(x: a.x + 200, y: a.y))
        try await a.wait(3.6); a.look = nil; a.emote(.beep); try await a.wait(1.2); b.dead = true
    }

    // Wisp

    static let haunt = Def(id: "haunt", label: "Haunt a window") { a, st, _ in
        try await a.exit(to: st)
        if let W = st.cover() {
            let y = W.frame.minY + min(W.frame.height * 0.45, 180)
            try await a.go(to: CGPoint(x: W.frame.minX - a.size * 0.9, y: y)); a.behind = W
            try await a.glide(to: CGPoint(x: W.frame.maxX + a.size * 0.9, y: y), speed: 150); a.behind = nil
        } else {
            let B = st.area(at: CGPoint(x: a.x, y: a.y)), y = a.y
            try await a.glide(to: CGPoint(x: B.minX - a.size, y: y), speed: 150)
            a.x = B.maxX + a.size
            try await a.glide(to: CGPoint(x: B.maxX - a.size * 1.2, y: y), speed: 150)
        }
        a.emote(.laugh); try await a.wait(1.2); try await a.home(from: st)
    }
    static let boo = Def(id: "boo", label: "Boo the pointer") { a, st, _ in
        try await a.exit(to: st)
        let c = st.pointer(); a.alpha = 0.35
        try await a.go(to: CGPoint(x: c.x - a.size * 1.3, y: c.y), speed: 120)
        try await a.wait(0.4); a.alpha = 1; a.look = { st.pointer() }; a.emote(.boo); try await a.wait(1.6)
        a.emote(.laugh); try await a.wait(1); a.look = nil; try await a.home(from: st)
    }
    static let candle = Def(id: "candle", label: "Candle") { a, _, d in
        d.hold(.candle); try await a.wait(3)
        d.held?.lit = false; d.add(PuffProp(at: CGPoint(x: a.x + a.size * 0.42, y: a.y - a.size * 0.1)))
        a.emote(.vanish); try await a.wait(2.4); d.hold(nil)
    }

    // Miso

    static let knock = Def(id: "knock", label: "Knock it off") { a, st, d in
        let L = st.longestLedge(), px = L.x1 - a.size * 0.45
        let pen = d.add(PencilProp(at: CGPoint(x: px, y: L.y), stage: st))
        let atPen: () -> CGPoint = { [unowned pen] in CGPoint(x: pen.x, y: pen.y) }
        try await a.exit(to: st); try await a.go(to: CGPoint(x: px - a.size * 1.1, y: a.stand(on: L.y)))
        a.look = atPen; try await a.wait(0.9); a.look = { st.pointer() }; try await a.wait(1)   // eye contact first
        a.look = atPen; try await a.go(to: CGPoint(x: px - a.size * 0.6, y: a.stand(on: L.y)), speed: 120, glide: true)
        pen.push(170); a.emote(.happy); try await a.wait(1.6)
        a.emote(.laugh); try await a.wait(1); a.look = nil; try await a.home(from: st)
    }
    static let yarn = Def(id: "yarn", label: "Yarn ball") { a, st, d in
        let L = st.longestLedge()
        try await a.exit(to: st)
        let y = d.add(YarnProp(at: CGPoint(x: L.x0 + a.size * 0.4, y: L.y), speed: 260, stage: st))
        a.look = { [unowned y] in CGPoint(x: y.x, y: y.y) }
        _ = try await chase(a, st, target: { [unowned y] in CGPoint(x: y.x - a.size * 0.55, y: a.stand(on: st.ground(x: y.x, from: y.y - 1))) }, for: 6, near: a.size * 0.35)
        a.emote(.purr); try await a.wait(2.2); a.look = nil; try await a.home(from: st)
    }
    static let toyMouse = Def(id: "mouse", label: "Toy mouse") { a, st, d in
        let m = d.add(ToyMouseProp(in: st.area(at: CGPoint(x: a.x, y: a.y)), floor: st.floorLedge(near: CGPoint(x: a.x, y: a.y)).y))
        a.look = { [unowned m] in CGPoint(x: m.x, y: a.y) }
        for _ in 0..<2 { try await a.go(to: CGPoint(x: m.x - a.size * 0.5, y: a.y)); try await a.bounce(0.8) }
        a.emote(.purr); try await a.wait(2.2); a.look = nil; m.dead = true
    }

    // Sol

    static let sunrise = Def(id: "sunrise", label: "Sunrise") { a, st, d in
        try await a.exit(to: st); try await rise(a, st, d, duration: 2.4, stars: false)
        try await a.wait(1.8); a.emote(.happy); try await a.wait(1); try await a.home(from: st)
    }
    static let roll = Def(id: "roll", label: "Roll off a window") { a, st, _ in
        let L = st.longestLedge()
        try await a.exit(to: st); try await a.go(to: CGPoint(x: L.x0 + a.size * 0.6, y: a.stand(on: L.y)))
        var v: CGFloat = 0
        while a.x < L.x1 + a.size * 0.1 {
            let dt = try await a.step()
            v = min(260, v + 400 * dt); a.x += v * dt; a.rot += v * dt / (a.size * 0.5)
        }
        a.vx = v; try await a.fall(); a.rot = 0
        a.emote(.confused); try await a.wait(1.6); try await a.home(from: st)
    }
    static let sunglasses = Def(id: "cool", label: "Sunglasses") { a, _, d in
        d.hold(.sunglasses); a.emote(.proud); try await a.wait(3.2); d.hold(nil); try await a.wait(0.6)
    }

    // Hoot

    static let perch = Def(id: "perch", label: "Perch") { a, st, _ in
        let L = st.ledge()
        try await a.exit(to: st); try await a.go(to: CGPoint(x: L.x1 - a.size * 0.5, y: a.stand(on: L.y)))
        a.emote(.headturn); try await a.wait(2.6)
        say(a, "hoo", y: -0.85); try await a.wait(1.2)
        try await a.home(from: st)
    }
    static let swoop = Def(id: "swoop", label: "Swoop at the pointer") { a, st, _ in
        try await a.exit(to: st)
        let c = st.pointer(), s = st.clamp(CGPoint(x: c.x - 260, y: c.y - 200), margin: a.size * 0.6)
        try await a.go(to: s); a.look = { st.pointer() }; try await a.wait(0.5)
        let e = st.clamp(CGPoint(x: c.x + 260, y: c.y - 160), margin: a.size * 0.6), mid = CGPoint(x: c.x, y: c.y + a.size * 0.6)
        var flap: CGFloat = 0, last: CGFloat = 0
        try await waitFor(a, 1.1) { u in
            a.x = (1 - u) * (1 - u) * s.x + 2 * u * (1 - u) * mid.x + u * u * e.x
            a.y = (1 - u) * (1 - u) * s.y + 2 * u * (1 - u) * mid.y + u * u * e.y
            flap -= (u - last) * 1.1; last = u
            if flap <= 0 { a.engine.wave(); flap = 0.3 }
        }
        a.emote(.laugh); try await a.wait(1.2); a.look = nil; try await a.home(from: st)
    }
    static let nightWatch = Def(id: "watch", label: "Night watch") { a, _, _ in
        a.look(at: CGPoint(x: a.x - 300, y: a.y)); try await a.wait(1)
        a.look(at: CGPoint(x: a.x + 300, y: a.y)); try await a.wait(1); a.look = nil
        a.emote(.headturn); try await a.wait(2.6)
    }

    // Ember

    static let marshmallow = Def(id: "marshmallow", label: "Roast a marshmallow") { a, st, d in
        let L = st.ledge(), p = spot(a, on: L, margin: a.size)
        try await a.exit(to: st); try await a.go(to: p)
        d.hold(.marshmallow); a.look(at: CGPoint(x: a.x + 200, y: a.y - 120))
        try await waitFor(a, 4) { d.held?.toast = $0 }
        a.emote(.happy); try await a.wait(0.8); d.hold(nil); a.look = nil; a.emote(.love); try await a.wait(1.6)
        try await a.home(from: st)
    }
    static let sparks = Def(id: "sparks", label: "Light up the Dock") { a, st, d in
        let D = st.dockLedge()
        try await a.exit(to: st)
        for i in 0..<5 {
            let x = D.x0 + (D.x1 - D.x0) * CGFloat(i) / 4
            try await a.go(to: CGPoint(x: x, y: a.stand(on: D.y) - a.size * 0.25), speed: 320)
            for _ in 0..<6 { d.add(EmberSparkProp(at: CGPoint(x: x + .random(in: -8...8), y: D.y + 18))) }
            try await a.wait(0.2)
        }
        a.emote(.proud); try await a.wait(1.2); try await a.home(from: st)
    }
    static let toast = Def(id: "toast", label: "Toast") { a, st, d in
        let t = d.add(ToasterProp(at: CGPoint(x: a.x + a.size * 0.9, y: st.floorLedge(near: CGPoint(x: a.x, y: a.y)).y)))
        a.look(at: CGPoint(x: a.x + 200, y: a.y))
        try await a.wait(2.6); a.emote(.surprised); try await a.wait(0.8); a.emote(.happy); try await a.wait(1.2); a.look = nil; t.dead = true
    }

    // Sprout

    static let rain = Def(id: "rain", label: "Rain cloud") { a, st, d in
        let L = st.ledge(), p = spot(a, on: L, margin: a.size)
        try await a.exit(to: st); try await a.go(to: p)
        let c = d.add(CloudProp(over: a)); a.look(at: CGPoint(x: a.x, y: a.y - 300)); try await a.wait(2.6)
        a.emote(.bloom); try await a.wait(2.2); c.leave(); a.look = nil; try await a.wait(0.6)
        a.emote(.happy); try await a.wait(0.8); try await a.home(from: st)
    }
    static let sunbathe = Def(id: "sunbathe", label: "Sunbathe") { a, st, d in
        let L = st.ledge(), p = spot(a, on: L, margin: a.size), s = d.add(SunspotProp(x: p.x, y: L.y))
        try await a.exit(to: st); try await a.go(to: p)
        try await a.wait(0.5); a.emote(.grow); try await a.wait(2); a.emote(.happy); try await a.wait(1.2)
        s.fade(); try await a.home(from: st)
    }
    static let water = Def(id: "water", label: "Watering can") { a, _, d in
        d.hold(.wateringCan); try await a.wait(2); a.emote(.bloom); try await a.wait(2.2); d.hold(nil)
    }

    // Pixel

    static let hack = Def(id: "hack", label: "Hack") { a, st, d in
        try await a.exit(to: st)
        let p = st.randomPoint(in: st.area(at: CGPoint(x: a.x, y: a.y)), mx: 0.25, my: 0.4)
        try await a.go(to: CGPoint(x: p.x, y: a.stand(on: st.ground(x: p.x, from: p.y))))
        let t = d.add(MiniTermProp(at: CGPoint(x: a.x + a.size * 1.6, y: a.y - a.size * 0.9), lines: ["$ make coffee", "brewing…", "done ✓"]))
        a.emote(.type); a.look(at: CGPoint(x: a.x + 200, y: a.y - 100)); try await a.wait(3.2)
        a.emote(.proud); try await a.wait(1); t.close(); a.look = nil; try await a.wait(0.3); try await a.home(from: st)
    }
    /// The DVD screensaver: Pixel bounces around its display, changing colour at each edge.
    static let screensaver = Def(id: "dvd", label: "Screensaver") { a, st, d in
        try await a.exit(to: st)
        let B = st.area(at: CGPoint(x: a.x, y: a.y)), colors = [BotState.working.hex, BotState.dizzy.hex, BotState.finished.hex, BotState.approval.hex, BotState.thinking.hex]
        let own = a.engine.paletteOverrides
        let paint: (Int) -> Void = { i in
            let c = RGB(hex: colors[i % colors.count])
            a.engine.paletteOverrides = own.merging(["top": c.mix(RGB(1, 1, 1), 0.35).hex, "bottom": c.hex]) { $1 }
        }
        var vx: CGFloat = Bool.random() ? 240 : -240, vy: CGFloat = 170, ci = 0, t: CGFloat = 0
        paint(0)
        let h = a.size * 0.55
        while t < 7 {
            let dt = try await a.step()
            t += dt; a.x += vx * dt; a.y += vy * dt
            var hits = 0
            if a.x < B.minX + h { a.x = B.minX + h; vx = abs(vx); hits += 1 }
            if a.x > B.maxX - h { a.x = B.maxX - h; vx = -abs(vx); hits += 1 }
            if a.y < B.minY + h { a.y = B.minY + h; vy = abs(vy); hits += 1 }
            if a.y > B.maxY - h { a.y = B.maxY - h; vy = -abs(vy); hits += 1 }
            if hits > 0 { ci += 1; paint(ci) }
            if hits > 1 { a.emote(.laugh); d.add(TwinklesProp(CGRect(x: a.x - 60, y: a.y - 60, width: 120, height: 120), count: 8, life: 1.2)) }
        }
        a.engine.paletteOverrides = own
        try await a.home(from: st)
    }
    static let matrix = Def(id: "matrix", label: "Matrix") { a, st, d in
        let m = d.add(MatrixRainProp(st.area(at: CGPoint(x: a.x, y: a.y)))); a.emote(.type); try await a.wait(3.8); m.dead = true
    }

    // Kai

    static let coffee = Def(id: "coffee", label: "Coffee break") { a, st, d in
        let L = st.ledge(), p = spot(a, on: L, margin: a.size)
        try await a.exit(to: st); d.hold(.mug); try await a.go(to: p)
        for _ in 0..<3 {
            a.engine.anim(.pitch, keys: [TweenKey(target: 0.25, duration: 250, ease: Ease.out), TweenKey(target: 0.25, duration: 350, ease: Ease.lin),
                                         TweenKey(target: 0, duration: 300, ease: Ease.inOut)])
            try await a.wait(1.1)
        }
        say(a, "ahh", life: 1.2, y: -0.75); a.emote(.happy); try await a.wait(1.2)
        d.hold(nil); try await a.home(from: st)
    }
    static let gust = Def(id: "wind", label: "Gust of wind") { a, st, d in
        let L = st.longestLedge()
        try await a.exit(to: st); try await a.go(to: CGPoint(x: L.x0 + a.size * 0.8, y: a.stand(on: L.y)))
        d.add(WindProp(st.area(at: CGPoint(x: a.x, y: a.y)), duration: 3.8)); try await a.wait(0.6)
        a.engine.memory.flags[KaiBuddy.wigOffFlag] = "1"
        let w = d.add(WigProp(at: CGPoint(x: a.x, y: a.y - a.size * 0.35), size: a.size, stage: st))
        a.emote(.surprised); a.look = { [unowned w] in CGPoint(x: w.x, y: w.y) }; try await a.wait(0.9)
        _ = try await chase(a, st, target: { [unowned w] in
            CGPoint(x: w.x, y: a.stand(on: st.ground(x: w.x, from: w.landed ? w.y - 1 : a.y - a.size)))
        }, for: 7, near: a.size * 0.4)
        w.dead = true; a.engine.memory.flags[KaiBuddy.wigOffFlag] = nil; a.look = nil
        a.emote(.glasses); try await a.wait(1.6); try await a.home(from: st)
    }
    static let phone = Def(id: "phone", label: "Phone") { a, _, d in
        d.hold(.phone); a.look(at: CGPoint(x: a.x + 100, y: a.y + 200)); try await a.wait(1.6)
        a.emote(.laugh); try await a.wait(1.8); d.hold(nil); a.look = nil
    }

    // Memo

    static let tip = Def(id: "tip", label: "“It looks like you’re…”") { a, st, d in
        try await a.exit(to: st)
        let c = st.pointer(), p = st.clamp(CGPoint(x: c.x + a.size * 1.6, y: c.y), margin: a.size * 0.6)
        try await a.go(to: CGPoint(x: p.x, y: a.stand(on: st.ground(x: p.x, from: p.y))))
        a.look = { st.pointer() }; a.emote(.tap); try await a.wait(1.1)
        d.add(BalloonProp(over: a, text: "It looks like you’re writing code. Would you like", popAt: 2.4))   // …and it stops itself
        try await a.wait(2.6)
        a.emote(.reshape); say(a, "never mind", life: 1.4, y: -0.75); try await a.wait(1.8)
        a.emote(.laugh); try await a.wait(1); a.look = nil; try await a.home(from: st)
    }
    static let paper = Def(id: "paper", label: "Clip a sheet of paper") { a, st, d in
        let L = st.longestLedge(), x = min(max((L.x0 + L.x1) / 2, L.x0 + a.size), L.x1 - a.size)
        try await a.exit(to: st)
        let sheet = d.add(PaperSheetProp(x: x, floor: L.y, size: a.size))
        a.look = { [unowned sheet] in CGPoint(x: x, y: sheet.top) }
        try await a.go(to: CGPoint(x: x - a.size * 1.3, y: a.stand(on: L.y)))
        var waited: CGFloat = 0
        while !sheet.landed && waited < 4 { waited += try await a.step() }
        a.emote(.surprised); try await a.wait(0.5)
        // up onto the top edge: half the clip over the page, as a clip sits
        try await a.hop(to: CGPoint(x: x, y: sheet.top + a.size * 0.05))
        sheet.lift = a.size * 0.04; a.emote(.proud); try await a.wait(1.8)
        a.engine.wave(); try await a.wait(1); sheet.lift = 0
        try await a.hop(to: CGPoint(x: x + a.size * 1.3, y: a.stand(on: L.y))); sheet.leave(); a.look = nil
        try await a.wait(0.5); try await a.home(from: st)
    }
    static let shapes = Def(id: "shapes", label: "Bend into shapes") { a, _, _ in
        for (pose, emote) in [("heart", BotEmote.love), ("q", BotEmote.confused)] {
            a.engine.memory.flags[MemoBuddy.poseFlag] = pose; a.emote(emote); try await a.wait(1.8)
            a.engine.memory.flags[MemoBuddy.poseFlag] = nil; try await a.wait(0.8)
        }
        a.emote(.proud); try await a.wait(1)
    }
}
