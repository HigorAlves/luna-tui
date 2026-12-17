import Foundation
import LunaDesign
import CoreGraphics
import BuddyEngine

// MARK: - Clock

/// What a scene script awaits: the next frame, and how long it was. A scene
/// reads as a script ("go there, wait, wink, go home") while the director
/// advances it frame by frame. Cancelling the script's task stops it at its
/// next frame.
@MainActor
final class SceneClock {
    private var waiters: [CheckedContinuation<CGFloat, Never>] = []
    /// Seconds ticked so far.
    private(set) var now: Double = 0
    /// How many scripts are waiting for the next frame.
    var waiting: Int { waiters.count }

    /// Advances every waiting script by `dt` seconds.
    func tick(_ dt: Double) {
        now += dt
        let w = waiters
        waiters = []
        for c in w { c.resume(returning: CGFloat(dt)) }
    }

    /// Lets every waiting script go without a frame passing: once the scene
    /// is over and their tasks are cancelled, each ends here instead of at
    /// the next scene's first frame.
    func flush() {
        let w = waiters
        waiters = []
        for c in w { c.resume(returning: 0) }
    }

    func frame() async throws -> CGFloat {
        try Task.checkCancellation()
        let dt = await withCheckedContinuation { waiters.append($0) }
        try Task.checkCancellation()
        return dt
    }
}

// MARK: - Stages

enum SceneStageKind { case desktop, island }

/// Where a scene plays. The same script plays out on the desktop — windows,
/// displays, the real pointer — or inside the open island, when going out is
/// not allowed.
@MainActor
protocol SceneStage: AnyObject {
    var kind: SceneStageKind { get }
    /// The buddy's size on this stage, in points.
    var size: CGFloat { get }
    /// Just under the notch: where a buddy comes out and goes back in.
    var notchExit: CGPoint { get }
    func ledge() -> Ledge
    func longestLedge() -> Ledge
    func floorLedge(near p: CGPoint) -> Ledge
    func dockLedge() -> Ledge
    func cover() -> SceneWindow?
    /// The window a ledge belongs to, as it is now.
    func window(_ id: Int?) -> SceneWindow?
    func ground(x: CGFloat, from y: CGFloat) -> CGFloat
    func pointer() -> CGPoint
    /// The usable area around `p`: its display, or the island's box.
    func area(at p: CGPoint) -> CGRect
    /// Another display's area, if there is one.
    func otherArea(than r: CGRect) -> CGRect
    func clamp(_ p: CGPoint, margin: CGFloat) -> CGPoint
    /// Where to cross between displays going from `a` to `b`, and which way.
    func crossing(from a: CGPoint, to b: CGPoint, size: CGFloat) -> (point: CGPoint, dir: CGFloat)?
}

extension SceneStage {
    func randomPoint(in r: CGRect, mx: CGFloat = 0.2, my: CGFloat = 0.25) -> CGPoint {
        CGPoint(x: .random(in: r.minX + r.width * mx ... r.maxX - r.width * mx),
                y: .random(in: r.minY + r.height * my ... r.maxY - r.height * my))
    }
}

/// The real desktop. Its world is refreshed by the director as windows move.
@MainActor
final class DesktopStage: SceneStage {
    var world: SceneWorld { didSet { surfaces = nil } }
    /// What the world has to land on, worked out once per world: it changes
    /// twice a second, and the ground is asked for every frame.
    private var surfaces: [Ledge]?
    /// The notch, or the compact island where there is none, in global points.
    var notch: CGRect
    var size: CGFloat
    /// Where the pointer is now. The world's own is as old as the world, up
    /// to half a second: a scene following it would follow in steps. A
    /// made-up desktop (tests) has none, and keeps the pointer it was given.
    private let livePointer: (() -> CGPoint)?

    init(world: SceneWorld, notch: CGRect, size: CGFloat, pointer: (() -> CGPoint)? = nil) {
        self.world = world; self.notch = notch; self.size = size; livePointer = pointer
    }

    let kind = SceneStageKind.desktop
    var notchExit: CGPoint { CGPoint(x: notch.midX, y: notch.maxY + size * 0.8) }

    private var islandDisplay: SceneDisplay { world.displays.first(where: \.hasIsland) ?? world.displays[0] }

    func ledge() -> Ledge { world.ledges(minLength: size * 1.3).randomElement() ?? world.floor(islandDisplay) }
    func longestLedge() -> Ledge { world.ledges(minLength: size * 2).max { $0.length < $1.length } ?? world.floor(islandDisplay) }
    func floorLedge(near p: CGPoint) -> Ledge { world.floor(world.display(at: p) ?? islandDisplay) }
    func dockLedge() -> Ledge { world.dock() }
    func cover() -> SceneWindow? { world.covers(size: size).randomElement() }
    func window(_ id: Int?) -> SceneWindow? { id.flatMap { id in world.windows.first { $0.id == id } } }
    func ground(x: CGFloat, from y: CGFloat) -> CGFloat {
        let s = surfaces ?? world.surfaces()
        surfaces = s
        return world.ground(x: x, from: y, on: s)
    }
    func pointer() -> CGPoint { livePointer?() ?? world.pointer }
    func area(at p: CGPoint) -> CGRect { (world.display(at: p) ?? world.nearestDisplay(to: p)).visible }
    func otherArea(than r: CGRect) -> CGRect { world.displays.map(\.visible).first { $0 != r } ?? r }
    func clamp(_ p: CGPoint, margin: CGFloat) -> CGPoint { world.clamp(p, margin: margin) }

    func crossing(from a: CGPoint, to b: CGPoint, size: CGFloat) -> (point: CGPoint, dir: CGFloat)? {
        let d0 = world.display(at: a) ?? world.nearestDisplay(to: a), d1 = world.display(at: b) ?? world.nearestDisplay(to: b)
        guard d0 != d1 else { return nil }
        let dir: CGFloat = d1.frame.minX >= d0.frame.maxX - 1 ? 1 : -1
        let bx = dir > 0 ? d0.frame.maxX : d0.frame.minX
        let by = min(a.y, b.y, min(d0.visible.maxY, d1.visible.maxY) - size * 1.2)
        return (CGPoint(x: bx, y: by), dir)
    }
}

/// The open island as a little stage: a floor, two walls, a firefly when the
/// pointer is not inside.
@MainActor
final class IslandStage: SceneStage {
    let box: CGRect
    /// The island's own shape: nothing a scene draws goes past it.
    let clip: CGRect
    private let realPointer: () -> CGPoint
    let size: CGFloat

    init(box: CGRect, size: CGFloat = 46, clip: CGRect? = nil, pointer: @escaping () -> CGPoint) {
        self.box = box; self.size = size; self.clip = clip ?? box; realPointer = pointer
    }

    let kind = SceneStageKind.island
    var notchExit: CGPoint { CGPoint(x: box.midX, y: box.maxY - size * 0.6) }
    func ledge() -> Ledge { Ledge(x0: box.minX + size, x1: box.maxX - size, y: box.maxY) }
    func longestLedge() -> Ledge { ledge() }
    func floorLedge(near p: CGPoint) -> Ledge { ledge() }
    func dockLedge() -> Ledge { ledge() }
    func cover() -> SceneWindow? { nil }
    func window(_ id: Int?) -> SceneWindow? { nil }
    func ground(x: CGFloat, from y: CGFloat) -> CGFloat { box.maxY }
    func pointer() -> CGPoint {
        let p = realPointer()
        if box.contains(p) { return p }
        let t = CFAbsoluteTimeGetCurrent()   // a firefly stands in for the pointer
        return CGPoint(x: box.midX + sin(t * 0.9) * box.width * 0.36, y: box.midY + sin(t * 1.7) * box.height * 0.22)
    }
    func area(at p: CGPoint) -> CGRect { box }
    func otherArea(than r: CGRect) -> CGRect { box }
    func clamp(_ p: CGPoint, margin: CGFloat) -> CGPoint {
        CGPoint(x: min(max(p.x, box.minX + margin), box.maxX - margin), y: min(max(p.y, box.minY), box.maxY - margin))
    }
    func crossing(from a: CGPoint, to b: CGPoint, size: CGFloat) -> (point: CGPoint, dir: CGFloat)? { nil }
}

// MARK: - The actor

/// How a buddy gets around.
enum MoveStyle { case float, hover, fly, hop
    static func of(_ id: BuddyID) -> MoveStyle {
        switch id {
        case .chip: .hover
        case .hoot: .fly
        case .miso, .sprout, .pixel, .kai, .memo, .bruk: .hop
        default: .float
        }
    }
}

/// One buddy out of the notch: its own engine, a position in global
/// points, and the ways it moves. Ported from `Actor` in scenes.js.
@MainActor
final class SceneActor {
    /// Its size at home, in the island's ear.
    static let homeSize: CGFloat = 20
    /// Its size at home: the compact island's ear, or the open island's
    /// buddy when it plays where it already sits.
    var restSize = SceneActor.homeSize

    let buddy: BuddyID
    let engine = BotEngine()
    let clock: SceneClock
    /// Where it sits when home, in global points.
    var home: CGPoint

    var x: CGFloat, y: CGFloat
    var size = SceneActor.homeSize
    var rot: CGFloat = 0
    var alpha: CGFloat = 1
    private(set) var out = false
    private(set) var stage: (any SceneStage)?
    /// The window it is behind, which hides the part of it inside that window.
    var behind: SceneWindow?
    var thrust: CGFloat = 0
    /// Where it looks; nil looks where it is going.
    var look: (() -> CGPoint)?
    var vx: CGFloat = 0, vy: CGFloat = 0
    var grabbed = false
    /// True while a toss plays out; the script waits.
    var recovering = false
    /// Set when it was moved by hand: a movement in progress starts again from here.
    var displaced = false
    private(set) var speedX: CGFloat = 0
    private var lastX: CGFloat?
    /// Told when it lands, so the scene can kick up dust.
    var onLand: ((CGPoint) -> Void)?

    init(buddy: BuddyID, clock: SceneClock, home: CGPoint) {
        self.buddy = buddy
        self.clock = clock
        self.home = home
        x = home.x; y = home.y
        engine.buddy = buddy
        engine.cue = .none
        engine.setState(.idle, force: true)
    }

    var style: MoveStyle { MoveStyle.of(buddy) }

    /// From the centre to the lowest point (pot, stand, rays), as a share of the size.
    static func footRatio(_ id: BuddyID) -> CGFloat {
        switch id {
        case .luna: 0.49
        case .chip: 0.48
        case .wisp: 0.51
        case .miso: 0.49
        case .sol: 0.6
        case .hoot: 0.53
        case .ember: 0.53
        case .sprout: 0.6
        case .pixel: 0.52
        case .kai: 0.56
        case .memo: 0.53
        case .bruk: 0.52
        }
    }
    var foot: CGFloat { Self.footRatio(buddy) * size }

    /// The centre height that stands on `surface` — at the stage's full size,
    /// since scenes pick their spots before the buddy has grown out.
    func stand(on surface: CGFloat) -> CGFloat { surface - Self.footRatio(buddy) * (stage?.size ?? size) }

    /// The stage a scene is about to play on: scenes pick their spots with
    /// `stand(on:)` before the buddy has come out.
    func prepare(for st: any SceneStage) { stage = st }

    /// Plays an emote, quietly: scenes are ambient.
    func emote(_ e: BotEmote) { engine.triggerEmote(e, silent: true) }

    /// Looks at a fixed point, or nowhere in particular.
    func look(at p: CGPoint?) { look = p.map { q in { q } } }

    /// Puts it straight onto a stage (tests, and a scene resuming after a toss).
    func place(stage st: any SceneStage, at p: CGPoint) {
        stage = st; out = true; size = st.size; x = p.x; y = p.y
    }

    func snapHome() {
        x = home.x; y = home.y; size = restSize; rot = 0; alpha = 1; out = false; stage = nil
        behind = nil; look = nil; thrust = 0; vx = 0; vy = 0; grabbed = false; recovering = false; displaced = false
    }

    /// Advances its engine and gaze one frame.
    func update(dt: Double) {
        let v = dt > 0 ? (x - (lastX ?? x)) / CGFloat(dt) : 0
        lastX = x
        speedX += (v - speedX) * (1 - pow(0.001, CGFloat(dt)))
        if let l = look?() {
            engine.lookX = tanh((l.x - x) / 220); engine.lookY = -tanh((l.y - y) / 180)
        } else if out && abs(speedX) > 30 {
            engine.lookX = tanh(speedX / 260) * 0.9; engine.lookY = 0
        } else {
            engine.lookX = 0; engine.lookY = 0
        }
        engine.update(dt: dt)
    }

    // MARK: Waiting

    /// One frame of the scene: held while it is being carried or recovering from a toss.
    func step() async throws -> CGFloat {
        var dt = try await clock.frame()
        while grabbed || recovering { dt = try await clock.frame() }
        return dt
    }

    func wait(_ seconds: CGFloat) async throws {
        var t: CGFloat = 0
        while t < seconds { t += try await step() }
    }

    // MARK: Moving

    private func speed(_ given: CGFloat?) -> CGFloat {
        let base = given ?? { switch style { case .float: 250; case .hover: 300; case .fly: 380; case .hop: 250 } }()
        return base * (stage?.kind == .island ? 0.55 : 1)
    }

    /// Goes to `p` its own way — crossing between displays where both are tall enough.
    func go(to p: CGPoint, speed s: CGFloat? = nil, glide: Bool = false) async throws {
        if let st = stage, let c = st.crossing(from: CGPoint(x: x, y: y), to: p, size: size) {
            try await move(to: CGPoint(x: c.point.x - c.dir * 4, y: c.point.y), speed: s, glide: glide)
            try await move(to: CGPoint(x: c.point.x + c.dir * 4, y: c.point.y), speed: s, glide: glide)
        }
        try await move(to: p, speed: s, glide: glide)
    }

    func move(to p: CGPoint, speed s: CGFloat? = nil, glide: Bool = false) async throws {
        if style == .hop && !glide { try await hop(to: p) } else { try await self.glide(to: p, speed: s, arcs: !glide) }
    }

    /// Floats, hovers or flies to `p`, easing in and out; a flyer arcs and flaps.
    func glide(to p: CGPoint, speed s: CGFloat? = nil, arcs: Bool = true, tilts: Bool = true) async throws {
        let x0 = x, y0 = y, d = hypot(p.x - x0, p.y - y0)
        guard d >= 1 else { return }
        let T = max(0.25, d / speed(s)), arc = style == .fly && arcs ? min(90, d * 0.25) : 0
        var t: CGFloat = 0, flap: CGFloat = 0
        while t < T {
            let dt = try await step()
            t += dt
            if displaced { displaced = false; try await move(to: p, speed: s, glide: !arcs); return }
            let k = Ease.inOut(min(1, t / T))
            x = x0 + (p.x - x0) * k
            y = y0 + (p.y - y0) * k - arc * sin(k * .pi)
            rot = tilts ? (p.x - x0) / d * 0.16 * sin(k * .pi) : 0
            if style == .fly { flap -= dt; if flap <= 0 { engine.wave(); flap = 0.45 } }
            thrust = style == .hover ? sin(k * .pi) : 0
        }
        rot = 0; thrust = 0
    }

    /// Hops to `p` in arcs, squashing on take-off and landing.
    func hop(to p: CGPoint) async throws {
        let island = stage?.kind == .island
        let stepLength: CGFloat = island ? 60 : 115
        while true {
            let dx = p.x - x, dy = p.y - y, d = hypot(dx, dy)
            if d < 2 { x = p.x; y = p.y; break }
            let k = min(1, stepLength / d), tx = x + dx * k, ty = y + dy * k, x0 = x, y0 = y
            let h = max(22, (y0 - ty) + 26) * (island ? 0.6 : 1), T = 0.3 + min(0.3, abs(y0 - ty) / 600)
            engine.anim(.sy, keys: [TweenKey(target: 0.86, duration: 60, ease: Ease.out), TweenKey(target: 1.08, duration: 90, ease: Ease.out),
                                    TweenKey(target: 1, duration: 120, ease: Ease.out)])
            var t: CGFloat = 0
            while t < T {
                t += try await step()
                if displaced { displaced = false; try await hop(to: p); return }
                let u = min(1, t / T)
                x = x0 + (tx - x0) * u
                y = y0 + (ty - y0) * u - h * 4 * u * (1 - u)
                rot = (tx >= x0 ? 1 : -1) * 0.1 * sin(u * .pi)
            }
            x = tx; y = ty; rot = 0
            land(0.6)
            try await wait(0.05)
        }
    }

    /// A squash on landing, and dust.
    func land(_ k: CGFloat) {
        engine.anim(.sy, keys: [TweenKey(target: 1 - 0.14 * k, duration: 70, ease: Ease.out), TweenKey(target: 1, duration: 180, ease: Ease.back)])
        engine.anim(.sx, keys: [TweenKey(target: 1 + 0.12 * k, duration: 70, ease: Ease.out), TweenKey(target: 1, duration: 180, ease: Ease.back)])
        if k >= 0.6 && out { onLand?(CGPoint(x: x, y: y + foot)) }
    }

    /// A jump straight up and back onto the same spot.
    func bounce(_ h: CGFloat) async throws {
        let y0 = y, T = 0.36 + h * 0.12
        engine.anim(.sy, keys: [TweenKey(target: 0.82, duration: 70, ease: Ease.out), TweenKey(target: 1.1, duration: 90, ease: Ease.out),
                                TweenKey(target: 1, duration: 120, ease: Ease.out)])
        var t: CGFloat = 0
        while t < T { t += try await step(); let u = min(1, t / T); y = y0 - size * h * 4 * u * (1 - u) }
        y = y0
        land(1)
        try await wait(0.08)
    }

    /// Falls with gravity onto whatever is below, bouncing once if it lands hard.
    func fall() async throws {
        guard let st = stage else { return }
        while true {
            let dt = try await clock.frame()
            let prevFoot = y + foot
            vy += 1900 * dt; x += vx * dt; y += vy * dt; vx *= pow(0.3, dt)
            x = st.clamp(CGPoint(x: x, y: y), margin: size * 0.5).x
            let g = st.ground(x: x, from: prevFoot - 1)
            if y + foot >= g {
                y = g - foot
                if vy > 650 { vy = -vy * 0.32; land(1) } else { land(0.8); break }
            }
        }
        vx = 0; vy = 0
    }

    /// A tossed floater drifts to a stop where it is.
    func drift() async throws {
        guard let st = stage else { return }
        var t: CGFloat = 0
        while t < 0.9 {
            let dt = try await clock.frame()
            t += dt
            x += vx * dt; y += vy * dt; vx *= pow(0.05, dt); vy *= pow(0.05, dt)
            let c = st.clamp(CGPoint(x: x, y: y), margin: size * 0.5); x = c.x; y = c.y
        }
        vx = 0; vy = 0
    }

    // MARK: Out and home

    /// Out of the notch: drops out under it and grows to full size; a hopper then falls to the ground.
    func exit(to st: any SceneStage) async throws {
        stage = st; out = true
        let p = st.notchExit, x0 = x, y0 = y, s0 = size, T: CGFloat = 0.55
        var t: CGFloat = 0
        while t < T {
            t += try await step()
            let k = Ease.out(min(1, t / T))
            x = x0 + (p.x - x0) * k; y = y0 + (p.y - y0) * k; size = s0 + (st.size - s0) * k
        }
        x = p.x; y = p.y; size = st.size
        if style == .hop { try await fall() }
    }

    /// Back home: under the notch, then shrinks into the island's ear.
    func home(from st: any SceneStage, fast: Bool = false) async throws {
        behind = nil
        try await go(to: st.notchExit, speed: fast ? 800 : nil, glide: fast)
        let x0 = x, y0 = y, s0 = size, T: CGFloat = fast ? 0.25 : 0.4
        var t: CGFloat = 0
        while t < T {
            t += try await clock.frame()
            let k = Ease.inOut(min(1, t / T))
            x = x0 + (home.x - x0) * k; y = y0 + (home.y - y0) * k; size = s0 + (restSize - s0) * k
        }
        snapHome()
    }
}
