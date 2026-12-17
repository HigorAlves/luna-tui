import AppKit
import LunaDesign
import SwiftUI
import Observation
import BuddyEngine

/// A scene: a name, and the script that plays it.
struct SceneDefinition {
    typealias Script = @MainActor (SceneActor, any SceneStage, SceneDirector) async throws -> Void
    let id: String
    let label: String
    let run: Script
}

/// Runs one scene at a time: creates the actor and the stage, drives them
/// frame by frame while the overlay shows them, and handles the buddy
/// being clicked, carried, tossed or shooed. Triggers and guards decide when
/// a scene plays; see `SceneTriggers`.
@MainActor
@Observable
final class SceneDirector {
    static let shared = SceneDirector()

    @ObservationIgnored private let state: IslandState
    @ObservationIgnored private let overlay: SceneOverlayController

    init(state: IslandState = .shared, overlay: SceneOverlayController = .shared) {
        self.state = state
        self.overlay = overlay
    }

    let clock = SceneClock()
    private(set) var actor: SceneActor?
    /// Things the scene leaves on the stage, drawn behind or in front of the buddy.
    var props: [any SceneProp] = []
    /// A message the buddy brought, open beside it.
    var card: SceneCard?
    /// What the buddy holds.
    var held: HeldProp?
    private(set) var playing: SceneDefinition?
    private(set) var stage: (any SceneStage)?
    /// The screens a scene can land on, in global points: every display for a
    /// desktop scene, which may cross them, the island's alone for a scene
    /// inside it. The overlay keeps one panel on each for the whole scene.
    private(set) var screens: [CGRect] = []
    /// Which of `screens` draw this frame. A frame costs the same whatever is
    /// in it, and a display the scene is not on has nothing new to show: its
    /// canvas sleeps and its card is left out, while its panel waits there
    /// for the buddy to cross. Set only when it changes, so a view is told
    /// at a crossing and not every frame.
    private(set) var touched: Set<Int> = []
    /// When the scene last landed on each screen, on the scene's clock.
    @ObservationIgnored private var lastTouched: [Int: Double] = [:]

    @ObservationIgnored private var task: Task<Void, Never>?
    /// A toss playing out beside the script, which waits for it.
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var frameWatch: Timer?
    @ObservationIgnored private var checksWithoutFrame = 0
    @ObservationIgnored private var lastTick: Double = 0
    @ObservationIgnored private var lastWorldRead: Double = 0
    /// Whether the island was opened for this scene, and closes after it.
    @ObservationIgnored private var ownsIsland = false
    /// On its way home after `sendHome`.
    private(set) var goingHome = false
    /// Stands in for the real pointer (tests).
    @ObservationIgnored var pointerOverride: CGPoint?
    /// Stands in for the primary mouse button being down (tests).
    @ObservationIgnored var buttonDownOverride: Bool?
    /// Told when a scene ends, however it ended.
    @ObservationIgnored var onFinish: ((SceneDefinition) -> Void)?

    var isPlaying: Bool { playing != nil }

    // MARK: Playing

    /// Plays `scene` on the desktop, or inside the open island. `world` is
    /// the desktop the guards just read, when they did: it is not read twice.
    func play(_ scene: SceneDefinition, on kind: SceneStageKind, world: SceneWorld? = nil) {
        stopNow()
        switch kind {
        case .desktop:
            play(scene, stage: DesktopStage(world: world ?? SceneWorldReader.read(), notch: IslandGeometry.notch(), size: 64,
                                            pointer: { [unowned self] in pointer() }))
        case .island:
            openIslandStage()
            play(scene, stage: IslandGeometry.sceneStage())
            ownsIsland = true
        }
    }

    /// Plays `scene` on a stage already made. Frames come from the display,
    /// or from `step(dt:)` in tests.
    func play(_ scene: SceneDefinition, stage st: any SceneStage, home: CGPoint? = nil) {
        if isPlaying { stopNow() }
        let a = actorForCurrentBuddy(home: home, restSize: home == nil ? SceneActor.homeSize : st.size)
        a.prepare(for: st)
        stage = st
        playing = scene
        state.buddyIsOut = true
        // An island scene never leaves the island's screen, and its card
        // stays on it: one panel. A desktop scene may cross to any display.
        screens = (st as? DesktopStage)?.world.displays.map(\.frame) ?? [IslandGeometry.screenRect()]
        overlay.show(above: st.kind == .island, screens: screens, director: self)
        if !HookServer.isTestHost { startTicking() }
        generation += 1
        let gen = generation
        task = Task { @MainActor [weak self] in
            // Stopped before its first turn, it would still run up to its
            // first frame: the buddy put out, props left for the next scene.
            do { try Task.checkCancellation(); if let self { try await scene.run(a, st, self) } } catch {}
            if let self, self.generation == gen { self.finish() }
        }
    }

    /// Ends the scene the polite way: the buddy goes home, quickly.
    /// Once on its way, asking again changes nothing.
    func sendHome() {
        guard let a = actor, let st = stage, isPlaying, !goingHome else { return }
        goingHome = true
        task?.cancel()
        recovery?.cancel()
        props.removeAll { !($0 is DustProp) }
        card = nil
        held = nil
        a.look = nil; a.grabbed = false; a.recovering = false
        generation += 1
        let gen = generation
        task = Task { @MainActor [weak self] in
            if a.out { try? await a.home(from: st, fast: true) }
            if let self, self.generation == gen { self.finish() }
        }
    }

    /// Ends the scene at once: the buddy is simply home (screen sharing).
    func stopNow() {
        guard isPlaying || task != nil else { return }
        generation += 1
        task?.cancel()
        task = nil
        finish()
    }

    private func finish() {
        let ended = playing
        task = nil
        recovery?.cancel()
        recovery = nil
        // The clock stops here with the cancelled scripts still waiting on
        // it: let go now, they end; left there, they wake in the next scene.
        clock.flush()
        screens = []
        touched = []
        lastTouched = [:]
        checksWithoutFrame = 0
        props.removeAll()
        card = nil
        held = nil
        if let a = actor {
            a.snapHome()
            a.engine.memory.flags.removeAll()
            a.engine.setState(.idle)
            a.engine.paletteOverrides = state.buddySettings.palettes[a.buddy] ?? [:]
        }
        state.buddyIsOut = false
        overlay.hide()
        stopTicking()
        if ownsIsland { closeIslandStage() }
        ownsIsland = false
        goingHome = false
        stage = nil
        playing = nil
        if let ended { onFinish?(ended) }
    }

    private func actorForCurrentBuddy(home: CGPoint?, restSize: CGFloat) -> SceneActor {
        let id = state.buddySettings.buddy, at = home ?? IslandGeometry.home()
        if actor?.buddy != id { actor = SceneActor(buddy: id, clock: clock, home: at) }
        let a = actor!
        a.home = at
        a.restSize = restSize
        a.snapHome()
        a.engine.paletteOverrides = state.buddySettings.palettes[id] ?? [:]
        a.onLand = { [weak self] p in
            self?.props.append(DustProp(at: p, dir: -1))
            self?.props.append(DustProp(at: p, dir: 1))
        }
        return a
    }

    private func openIslandStage() {
        let s = state
        s.isPinned = true
        s.setView(.scene)
        NotificationCenter.default.post(name: .hookExpand, object: IslandView.scene)
    }

    private func closeIslandStage() {
        let s = state
        s.isPinned = false
        if s.view == .scene { NotificationCenter.closeIsland() }
    }

    // MARK: Frames

    /// Frames come from the island's screen, so the buddy moves in step with
    /// the display that draws it. A link is only as alive as its screen:
    /// asleep or unplugged, it would leave the scene out for good, so a slow
    /// timer watches for frames while one plays.
    private func startTicking() {
        stopTicking()
        lastTick = 0
        lastWorldRead = CACurrentMediaTime()   // the stage was made from a world just read
        let l = IslandGeometry.screen.displayLink(target: SceneFrameTarget(director: self), selector: #selector(SceneFrameTarget.frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkFrames() } }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        frameWatch = t
    }

    private func stopTicking() {
        link?.invalidate(); link = nil
        frameWatch?.invalidate(); frameWatch = nil
    }

    /// Once a second while a scene plays: three checks in a row without a
    /// frame and nobody is being shown the scene, so it ends. Three, because
    /// one stall of the main thread can put two checks back to back.
    func checkFrames() {
        checksWithoutFrame += 1
        if checksWithoutFrame >= 3 { stopNow() }
    }

    /// One display frame, shown at `now`: the desktop is re-read twice a
    /// second, as windows move. The first frame has none before it to measure
    /// from, and lasts one refresh.
    fileprivate func tick(at now: Double, refresh: Double) {
        let dt = min(0.05, max(0, lastTick > 0 ? now - lastTick : refresh))
        lastTick = now
        if let d = stage as? DesktopStage, now - lastWorldRead > 0.5 {
            lastWorldRead = now
            let notch = d.notch
            d.world = SceneWorldReader.read()
            d.notch = notch
        }
        step(dt: dt)
    }

    /// One frame: the scripts, the buddy, the props, the card, and whether
    /// the overlay should take the mouse.
    func step(dt: Double) {
        // A mouse-up the overlay never saw would leave the scene waiting on a
        // buddy nobody holds, for good.
        if actor?.grabbed == true, !buttonDown() { release() }
        checksWithoutFrame = 0
        clock.tick(dt)
        actor?.update(dt: dt)
        for p in props { p.update(CGFloat(dt)) }
        props.removeAll { $0.dead }
        held?.t += CGFloat(dt)
        let p = pointer()
        if let c = card, let a = actor, let st = stage { advance(c, dt: CGFloat(dt), actor: a, stage: st, pointer: p) }
        overlay.setInteractive(wantsMouse(at: p))
        touch()
    }

    // MARK: Screens

    /// How far around its centre a buddy draws, in sizes: its body, what it
    /// holds (the juggling balls rise 1.2 above it), its particles (1.6), its
    /// thruster and its shoo button — and as much again, since an emote may
    /// draw further. `ScenePropRenderingTests` holds the first three to it.
    static let actorReach: CGFloat = 3
    /// The card's tail (11) and its shadow (15 wide, 12 down) beyond its frame.
    static let cardReach: CGFloat = 48
    /// Added around everything: scripts move the buddy after the frame's
    /// screens are worked out, and a toss covers 23 points in a frame.
    static let inkPad: CGFloat = 48
    /// How long a screen goes on drawing after the scene left it. The last
    /// picture it draws has to be an empty one, and a paused timeline hands
    /// out no more: a quarter of a second is several frames at any refresh
    /// rate, and keeps a buddy at the edge from switching a screen on and off.
    static let linger: Double = 0.25

    /// Where a buddy draws: `actorReach` sizes around it, and below it as far
    /// as its contact shadow lies on whatever it would land on.
    static func reach(of a: SceneActor) -> CGRect {
        let r = a.size * actorReach
        return CGRect(x: a.x - r, y: a.y - r, width: r * 2, height: r + max(r, a.foot + contactShadowReach + a.size * 0.1))
    }

    /// Everything the scene draws this frame, as rectangles in global
    /// points. Nil when a prop cannot say where its ink goes.
    func ink() -> [CGRect]? {
        var ink: [CGRect] = []
        if let f = card?.frame { ink.append(f.insetBy(dx: -Self.cardReach, dy: -Self.cardReach)) }
        // Until the buddy is out nothing else is drawn, props included.
        guard let a = actor, a.out else { return ink }
        ink.append(Self.reach(of: a))
        for p in props {
            guard let b = p.bounds else { return nil }
            ink.append(b)
        }
        return ink
    }

    /// Works out which screens the scene lands on now. A screen wrongly
    /// left asleep would cut a prop off at its edge, which is worse than a
    /// frame drawn for nothing: everything is padded, and a prop that
    /// cannot say where it draws wakes them all.
    private func touch() {
        let now = clock.now, ink = ink(), pad = Self.inkPad
        var live = Set<Int>()
        for (i, s) in screens.enumerated() {
            if ink?.contains(where: { $0.insetBy(dx: -pad, dy: -pad).intersects(s) }) ?? true { lastTouched[i] = now }
            if let t = lastTouched[i], now - t < Self.linger { live.insert(i) }
        }
        if live != touched { touched = live }
    }

    /// The card follows the buddy, opens, counts down unless the pointer
    /// is on it, and closes once answered or out of time.
    private func advance(_ c: SceneCard, dt: CGFloat, actor a: SceneActor, stage st: any SceneStage, pointer p: CGPoint) {
        // In the island it stays on the island's screen, read once per scene.
        let bounds = st.kind == .island ? screens.first ?? IslandGeometry.screenRect() : st.area(at: CGPoint(x: a.x, y: a.y))
        SceneCardView.layout(c, actor: a, bounds: bounds, dt: dt)
        c.hover = c.frame?.insetBy(dx: -6, dy: -6).contains(p) ?? false
        c.age += dt
        if c.done != nil || c.t >= c.life { c.closing += dt } else if !c.hover { c.t += dt }
    }

    func pointer() -> CGPoint {
        if let p = pointerOverride { return p }
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: IslandGeometry.mainHeight - m.y)
    }

    private func buttonDown() -> Bool { buttonDownOverride ?? (NSEvent.pressedMouseButtons & 1 != 0) }

    // MARK: Touch

    func hitsBuddy(_ p: CGPoint) -> Bool {
        guard let a = actor, a.out else { return false }
        return hypot(p.x - a.x, p.y - a.y) < max(14, a.size * 0.55)
    }

    /// The overlay takes the mouse only over the buddy, its shoo button and its card.
    private func wantsMouse(at p: CGPoint) -> Bool {
        guard let a = actor, a.out else { return false }
        if a.grabbed { return true }
        if hypot(p.x - a.x, p.y - a.y) < a.size * 0.95 { return true }
        if let f = card?.frame, f.insetBy(dx: -6, dy: -6).contains(p) { return true }
        return false
    }

    /// Leaves `p` on the stage, and hands it back so the scene can steer it.
    @discardableResult
    func add<P: SceneProp>(_ p: P) -> P { props.append(p); return p }

    /// Puts something in the buddy's hands, or empties them.
    func hold(_ kind: HeldProp.Kind?, event: SceneEvent? = nil) { held = kind.map { HeldProp(kind: $0, event: event) } }

    /// The shoo button, by the buddy's head, while the pointer is near it.
    func shooButton(pointer p: CGPoint) -> CGPoint? {
        guard let a = actor, a.out, !a.grabbed, card == nil, hypot(p.x - a.x, p.y - a.y) < a.size * 0.9 else { return nil }
        return CGPoint(x: a.x + a.size * 0.5, y: a.y - a.size * 0.55)
    }

    func click() {
        guard let a = actor, a.out else { return }
        a.engine.triggerEmote([.happy, .laugh, .love, .surprised].randomElement()!, silent: true)
        a.engine.anim(.oy, keys: [TweenKey(target: -0.25, duration: 120, ease: Ease.out), TweenKey(target: 0, duration: 300, ease: Ease.back)])
    }

    /// Picks it up; false when it cannot be (home, or still landing from a toss).
    @discardableResult
    func grab() -> Bool {
        guard let a = actor, a.out, !a.recovering else { return false }
        a.grabbed = true
        a.behind = nil
        a.engine.triggerEmote(.surprised, silent: true)
        return true
    }

    func drag(to p: CGPoint, dt: CGFloat) {
        guard let a = actor, a.grabbed, let st = stage else { return }
        let c = st.clamp(p, margin: a.size * 0.5)
        a.vx = (c.x - a.x) / max(dt, 0.008); a.vy = (c.y - a.y) / max(dt, 0.008)
        a.x = c.x; a.y = c.y
        a.rot = min(0.6, max(-0.6, a.vx * 0.0007))
    }

    /// Let go: a hopper falls onto what is below, a floater drifts; then the scene carries on.
    func release() {
        guard let a = actor, a.grabbed else { return }
        a.grabbed = false
        a.rot = 0
        let fast = hypot(a.vx, a.vy) > 900
        a.vx = min(1400, max(-1400, a.vx)); a.vy = min(1400, max(-1400, a.vy))
        a.recovering = true
        // Cancelled when the scene ends or goes home: from then on the buddy
        // is no longer this task's to move.
        recovery = Task { @MainActor in
            if a.style == .hop { try? await a.fall() } else { try? await a.drift() }
            guard !Task.isCancelled else { return }
            a.engine.triggerEmote(fast ? .confused : .happy, silent: true)
            var t: CGFloat = 0
            while t < 0.6 { t += (try? await a.clock.frame()) ?? 0.6 }
            guard !Task.isCancelled else { return }
            a.recovering = false
            a.displaced = true
        }
    }

    /// Shooed: a sulk, and home.
    func shoo() {
        actor?.engine.triggerEmote([.sad, .annoyed].randomElement()!, silent: true)
        sendHome()
    }

    /// An answer from the message card, or its ×.
    func answer(_ choice: String) {
        guard let c = card, c.done == nil else { return }
        c.done = choice
    }
}

/// What the display link calls each frame: it wants an Objective-C target,
/// which the director is not.
private final class SceneFrameTarget: NSObject {
    private nonisolated(unsafe) weak var director: SceneDirector?

    @MainActor init(director: SceneDirector) { self.director = director }

    @objc func frame(_ link: CADisplayLink) {
        let now = link.targetTimestamp, refresh = link.duration, director = director
        MainActor.assumeIsolated { director?.tick(at: now, refresh: refresh) }
    }
}
