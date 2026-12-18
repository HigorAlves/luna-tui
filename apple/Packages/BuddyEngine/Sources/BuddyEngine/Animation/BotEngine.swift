import Foundation
import CoreGraphics
import SwiftUI

/// The buddy's simulation: its pose and the tweens moving it, its state's
/// look, its particles, the actions it has scheduled, and how soon it needs
/// another frame. It draws whichever `buddy` it is given (`BuddyDesign`);
/// the painting is in `BotEngine+Drawing.swift`.
///
/// Not `ObservableObject`: SwiftUI cannot observe it. A canvas redraws it
/// because its timeline ticks, on the clock `frameDemand` asks for.
@MainActor
public final class BotEngine {
    public init() {}

    /// Invoked when `slap()` records a third hit. Set by `BuddyController`.
    public var onDizzy: (() -> Void)?
    /// A session's colour for the body, for the designs that show one.
    var bodyColor: CGColor? = nil {
        didSet { if bodyColor != oldValue { wake() } }
    }

    // MARK: Buddy

    /// The buddy drawn. Nil draws Luna, with none of a buddy's own takes on the emotes.
    public var buddy: BuddyID? = nil {
        didSet {
            guard buddy != oldValue else { return }
            memory.reset()
            design = buddy.map { Buddies.design($0) }
            wake()
        }
    }
    private(set) var design: (any BuddyDesign)?
    /// The design a frame paints.
    var drawn: any BuddyDesign { design ?? Self.luna }
    private static let luna = Buddies.design(.luna)

    /// How the state shows besides the face (Settings → Buddy).
    public var cue: StateCue = .ringPip { didSet { if cue != oldValue { wake() } } }
    /// Wash the body with the state colour.
    public var tintBody = false { didSet { if tintBody != oldValue { wake() } } }
    /// The user's colours for the current buddy, by palette key.
    public var paletteOverrides: [String: String] = [:] { didSet { if paletteOverrides != oldValue { wake() } } }
    /// Eased values a buddy keeps between frames.
    public let memory = BuddyMemory()

    // MARK: Pose

    public var pose = BotPose() {
        // A step moves the pose all the time; only a write from outside is news.
        didSet { if !isUpdating && pose != oldValue { wake() } }
    }

    // Named access to the pose, so call sites read `engine.oy`, not `engine.pose.oy`.
    var yaw: CGFloat { get { pose.yaw } set { pose.yaw = newValue } }
    var pitch: CGFloat { get { pose.pitch } set { pose.pitch = newValue } }
    var roll: CGFloat { get { pose.roll } set { pose.roll = newValue } }
    public var tilt: CGFloat { get { pose.tilt } set { pose.tilt = newValue } }
    var open: CGFloat { get { pose.open } set { pose.open = newValue } }
    var sx: CGFloat { get { pose.sx } set { pose.sx = newValue } }
    var sy: CGFloat { get { pose.sy } set { pose.sy = newValue } }
    var oy: CGFloat { get { pose.oy } set { pose.oy = newValue } }
    var ox: CGFloat { get { pose.ox } set { pose.ox = newValue } }
    var tint: CGFloat { get { pose.tint } set { pose.tint = newValue } }
    public var morph: CGFloat { get { pose.morph } set { pose.morph = newValue } }
    var hands: CGFloat { get { pose.hands } set { pose.hands = newValue } }
    var blush: CGFloat { get { pose.blush } set { pose.blush = newValue } }
    var es: CGFloat { get { pose.es } set { pose.es = newValue } }
    var badgeS: CGFloat { get { pose.badgeS } set { pose.badgeS = newValue } }

    /// Where the pose eases to when no tween holds it.
    var tgYaw: CGFloat = 0, tgPitch: CGFloat = 0, tgTilt: CGFloat = 0
    var tgSy: CGFloat = 1, tgSx: CGFloat = 1
    /// The eyes' size: 1.08 under the pointer, 1 otherwise.
    var tgEs: CGFloat = 1 {
        didSet { if tgEs != oldValue { wake() } }
    }

    /// Room at the canvas's top for hearts to rise into; the body sits half of it lower.
    public var particleOverhang: CGFloat = 0 { didSet { if particleOverhang != oldValue { wake() } } }

    // MARK: Mailbox

    /// The mailbox's slot, as a fraction of R: shut 0, a file over it 0.20,
    /// swallowing 0.42. A spring takes `slotH` to `slotHTarget`.
    public var slotH: CGFloat = 0
    public var slotHTarget: CGFloat = 0 {
        didSet { if slotHTarget != oldValue { wake() } }
    }
    public var slotHVel: CGFloat = 0
    /// Chewing what it swallowed, for a moment after a gulp.
    var isChewing = false {
        didSet { if isChewing != oldValue { wake() } }
    }

    // MARK: State

    /// The body's colour now, easing towards the state's (`colT`).
    var col = BotEngine.components(BotStates[.idle]!.color)
    var colT = BotEngine.components(BotStates[.idle]!.color)
    var state: BotState = .idle
    var cfg: BotStateCfg = BotStates[.idle]!

    /// An emote's eyes, until `eyeOverrideUntil`; then `permanentEye`, if any.
    var eyeOverride: EyeShape? = nil { didSet { if eyeOverride != oldValue { wake() } } }
    var eyeOverrideUntil: Double = 0
    var permanentEye: EyeShape? = nil

    /// The Glow cue's badge, and which one it is.
    var badge: BadgeType? = nil
    var badgeKey = "none"

    /// The tweens running, by property, and the properties they hold.
    var tweens: [BotProp: Tween] = [:]
    var locks: Set<BotProp> = []

    var particles: [Particle] = []

    /// Where the pointer is, −1…1 each way (`look(x:y:)`).
    public var lookX: CGFloat = 0 { didSet { if lookX != oldValue { wake() } } }
    public var lookY: CGFloat = 0 { didSet { if lookY != oldValue { wake() } } }

    // MARK: Scheduled actions

    private struct ScheduledAction {
        /// On `CACurrentMediaTime()`'s clock.
        let dueAt: Double
        /// Nil cannot be cancelled.
        let group: ActionGroup?
        let run: (BotEngine) -> Void
    }

    private var scheduled: [ScheduledAction] = []

    /// Actions overdue by more than this are dropped instead of fired late. The
    /// engine stops updating while the island is hidden, so a pending action can
    /// become arbitrarily overdue — and a stale animation step looks worse than
    /// a skipped one.
    static let staleActionGrace: Double = 0.25

    /// Pending delayed actions. Exposed for tests.
    var pendingActionCount: Int { scheduled.count }

    // MARK: Time

    /// Longest step the simulation takes in one frame. Anything bigger — the
    /// island was hidden, the machine slept — is clamped so the buddy does not
    /// teleport when the clock jumps.
    static let maxFrameDelta: Double = 0.05

    /// The seconds on the clock every timestamp here comes from. A test sets its own and moves it by hand.
    public var clock: () -> CFTimeInterval = { CACurrentMediaTime() }

    var lastTime = CACurrentMediaTime()
    /// The engine's own clock's zero, set back a random few seconds so two
    /// buddies never breathe in step.
    public var t0 = CACurrentMediaTime() - Double.random(in: 0...5)
    var nextBlink = CACurrentMediaTime() + 2 + Double.random(in: 0...2)
    /// A wave in progress: when it began and when it ends.
    var waveUntil: Double = 0 { didSet { if waveUntil != oldValue { wake() } } }
    var waveStart: Double = 0
    /// When a sleeping or sweating buddy last gave off its z or its drop.
    var lastAmbient: Double = 0

    /// The last three slaps, for the third that makes it dizzy.
    var slapTimes: [Double] = []

    // MARK: Frame demand

    /// How often the picture needs redrawing, worked out after every step.
    public private(set) var frameDemand: FrameDemand = .display {
        didSet { if frameDemand != oldValue { onFrameDemandChange?(frameDemand) } }
    }
    /// Told when `frameDemand` changes, so whoever drives the frames can follow it.
    var onFrameDemandChange: ((FrameDemand) -> Void)?

    /// True inside `update(dt:)`: a step moves things all the time, and its
    /// own verdict at the end is what counts.
    private var isUpdating = false
    /// Steps since something last asked for a frame. A command gets two before
    /// the engine may rest: the draw between them is where a painter's eased
    /// values first see their new targets.
    private var stepsSinceWake = 0
    /// The host turns the ring's arc itself, in Core Animation, when its
    /// motion is a plain rotation (`RingLoop`): the engine then leaves the
    /// ring out of its picture, and no longer needs a frame to turn it.
    public var ringLoopsOutside = false { didSet { if ringLoopsOutside != oldValue { wake() } } }

    /// The radius the buddy was last drawn at, and the one the last step saw.
    /// Whether a drift or a pip's dots can be seen stepping depends on it.
    var drawnR: CGFloat = 0
    private var steppedR: CGFloat = 0

    /// A gap this small is a small fraction of a pixel at any size the buddy
    /// is drawn, so smoothing lands on its target instead of approaching it
    /// forever — a settled pose is exactly still, which is what lets the
    /// engine rest.
    nonisolated static let settledGap: CGFloat = 0.0005

    /// Points the gaze, unless the eyes would move by less than can be seen.
    /// Far from the island every move of the pointer shifts the target by a
    /// hair, and each shift would buy a second of frames to follow it.
    public func look(x: CGFloat, y: CGFloat) {
        let step = Self.gazeStep(R: drawnR)
        if abs(x - lookX) > step { lookX = x }
        if abs(y - lookY) > step { lookY = y }
    }

    /// The change of gaze that moves an eye a tenth of a point when the buddy
    /// is drawn at radius `R`: an eye travels about 0.31 R across the gaze's
    /// whole range.
    nonisolated static func gazeStep(R: CGFloat) -> CGFloat {
        R > 0 ? min(0.05, 0.1 / (0.31 * R)) : 0
    }

    /// The next frame must show something new. Every command and every input
    /// that changes ends up here.
    public func wake() {
        stepsSinceWake = 0
        if !isUpdating { frameDemand = .display }
    }

    /// Seconds elapsed since the last `update(dt:)`, clamped to
    /// `maxFrameDelta` and never negative.
    ///
    /// `now` must come from `CACurrentMediaTime()`. Every timestamp in here —
    /// `lastTime`, `t0`, tween start times, scheduled actions — is on that
    /// clock, so a wall-clock `Date` (a different epoch, hundreds of millions
    /// of seconds away) makes every frame clamp to the maximum and the
    /// simulation silently stops tracking real time.
    public func frameDelta(at now: Double) -> Double {
        min(Self.maxFrameDelta, max(0, now - lastTime))
    }

    // MARK: - Commands

    /// Takes on a state's look. Some states arrive with a gesture of their
    /// own: a roll when finished, a shake on an error, a hop for an approval.
    public func setState(_ newState: BotState, force: Bool = false) {
        guard newState != state || force else { return }
        let previous = state
        state = newState
        cfg = BotStates[newState]!
        wake()
        colT = Self.components(cfg.color)
        setTarget(key: .tint, value: cfg.tint)
        setTarget(key: .tilt, value: cfg.tilt)
        setBadge(cfg.badge)

        switch newState {
        case .finished:
            doRoll(duration: 1200, turns: 1)
            after(0.6) { $0.emit(.spark, count: 3) }
        case .error:
            anim(.ox, [(0.06, 70, Ease.out), (-0.05, 110, Ease.inOut), (0.025, 110, Ease.inOut), (0, 140, Ease.out)])
        case .approval:
            anim(.oy, [(-0.14, 200, Ease.out), (0, 380, Ease.back)])
        case .dizzy:
            doRoll(duration: 1600, turns: 2)
        case .question:
            blink()
        case .ratelimit:
            emit(.sweat, count: 1)
        default:
            // Idle to idle is no change worth a blink.
            if previous != .idle || newState != .idle { blink() }
        }
    }

    /// Swaps the badge: the old one shrinks away, then the new one pops in.
    func setBadge(_ next: BadgeType?) {
        let key = next?.key ?? "none"
        guard key != badgeKey else { return }
        badgeKey = key
        cancel(.badge)   // a newer badge supersedes any pending swap
        anim(.badgeS, [(0, 120, Ease.inOut)])
        after(0.13, group: .badge) { engine in
            engine.badge = next
            if next != nil { engine.anim(.badgeS, [(1, 340, Ease.back)]) }
        }
    }

    /// Shuts and opens the eyes, unless something already holds them.
    public func blink() {
        guard !locks.contains(.open) else { return }
        anim(.open, [(0.06, 110, Ease.inOut), (1, 190, Ease.out)])
    }

    /// Flattens and springs back, wider then taller: a slap's give.
    func squash() {
        anim(.sy, [(0.84, 90, Ease.out), (1.06, 170, Ease.out), (1, 220, Ease.inOut)])
        anim(.sx, [(1.12, 90, Ease.out), (0.97, 170, Ease.out), (1, 220, Ease.inOut)])
    }

    /// The mailbox swallows a dropped file: its slot opens wide, shuts, and it chews.
    public func gulp() {
        slotHTarget = 0.42
        cancel(.gulp)
        after(0.46, group: .gulp) { engine in
            engine.slotHTarget = 0
            engine.isChewing = true
            engine.after(0.80, group: .gulp) { $0.isChewing = false }
        }
        anim(.sy, [(0.78, 80, Ease.out), (1.18, 130, Ease.out), (1, 220, Ease.back)])
        anim(.sx, [(1.28, 80, Ease.out), (0.92, 130, Ease.out), (1, 220, Ease.back)])
        blink()
    }

    /// A click on the buddy. It squashes and glares; three within 2 s and
    /// it is dizzy (`onDizzy`).
    public func slap() {
        interruptGreet()
        guard state != .dizzy else { return }
        let now = clock()
        slapTimes = slapTimes.filter { now - $0 < 2 } + [now]
        BuddyEnvironment.playSound("slap")
        squash()
        guard slapTimes.count < 3 else {
            slapTimes = []
            onDizzy?()
            return
        }
        eyeOverride = .line
        eyeOverrideUntil = now + 1.0
        after(0.06) { _ in BuddyEnvironment.playSound("annoyed") }
    }

    /// Spins the eyes round the sphere `turns` times over `duration` milliseconds.
    func doRoll(duration: CGFloat, turns: CGFloat) {
        roll = 0
        anim(.roll, keys: [TweenKey(target: 2 * .pi * turns, duration: duration, ease: Ease.inOut)]) { [weak self] in
            self?.roll = 0
        }
    }

    /// The buddy's hello: happy eyes throughout, a hop, the hands out with a
    /// wave and a squash at 0.225 s, two blinks, the hands away at 1.395 s.
    func greet() {
        let now = clock()
        cancel(.greet)
        waveStart = now + 0.405
        waveUntil = now + 1.395
        eyeOverride = .happy
        eyeOverrideUntil = now + 1.8
        anim(.oy, [(-0.06, 220, Ease.out), (0, 220, Ease.back)])

        after(0.225, group: .greet) { engine in
            engine.anim(.hands, [(1, 280, Ease.out)])
            engine.anim(.sy, [(0.95, 100, Ease.out), (1, 260, Ease.back)])
            engine.anim(.sx, [(1.04, 100, Ease.out), (1, 260, Ease.back)])
            BuddyEnvironment.playSound("greet")
        }
        for blinkAt in [0.495, 1.35] { after(blinkAt, group: .greet) { $0.blink() } }
        after(1.395, group: .greet) { engine in
            engine.waveUntil = 0
            engine.anim(.hands, [(0, 200, Ease.inOut)])
        }
        // One last smile as it settles.
        after(1.575, group: .greet) { engine in
            engine.eyeOverride = .happy
            engine.eyeOverrideUntil = engine.clock() + 0.30
        }
    }

    /// Cuts a greeting short: the hands go away in 150 ms.
    func interruptGreet() {
        guard hands > 0.01 || clock() < waveUntil else { return }
        cancel(.greet)
        waveUntil = 0
        waveStart = 0
        anim(.hands, [(0, 150, Ease.inOut)])
    }

    /// The emote playing now, for painters that move their own parts with it.
    var emoteNow: (emote: BotEmote, start: Double, duration: Double)? { didSet { wake() } }

    func emoteProgress(at now: Double) -> EmoteProgress? {
        guard let e = emoteNow, now < e.start + e.duration else { return nil }
        return EmoteProgress(emote: e.emote, p: CGFloat(min(1, max(0, (now - e.start) / e.duration))), age: CGFloat(now - e.start))
    }

    /// Plays an emote: the shared emote's eyes, length and motion, with the
    /// current buddy's take on top (or instead). A signature emote the
    /// buddy does not have is ignored. `duration` overrides the length.
    public func triggerEmote(_ emote: BotEmote, duration: Double? = nil, silent: Bool = false) {
        let take = design?.take(emote)
        let shared = SharedEmotes.spec(emote)
        guard shared != nil || take != nil else { return }
        let length = duration ?? take?.duration ?? shared?.duration ?? 1.8
        let now = clock()
        if let eye = take?.eye ?? shared?.eye {
            eyeOverride = eye
            eyeOverrideUntil = now + length
        }
        emoteNow = (emote, now, length)
        if let shared, take?.replacesShared != true { shared.motion(self, length) }
        take?.motion?(self, length)
        if emote == .annoyed && !silent { after(0.06) { _ in BuddyEnvironment.playSound("annoyed") } }
    }

    /// `n` small hops in place.
    public func hop(_ n: Int, height h: CGFloat, ms: CGFloat = 140) {
        anim(.oy, keys: (0..<n).flatMap { _ in
            [TweenKey(target: -h, duration: ms, ease: Ease.out), TweenKey(target: 0, duration: ms, ease: Ease.easeIn)]
        })
    }

    /// A wave: the buddies that have an arm, an ear or an antenna wag it.
    public func wave(duration: Double = 1.6) {
        let now = clock()
        waveStart = now
        waveUntil = now + duration
    }

    // MARK: - Particles

    /// Particles from a point (body units: R × 1.3), fanned by `spread`.
    public func emitAt(_ type: Particle.ParticleType, count: Int, x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat,
                life: Double, spread: CGFloat = 0.2, grav: CGFloat = 0, text: String? = nil, size: CGFloat = 0.17) {
        wake()
        let jitter = { CGFloat.random(in: -0.5...0.5) }
        for i in 0..<count {
            particles.append(Particle(
                type: type,
                x: x + jitter() * spread, y: y + jitter() * spread * 0.5,
                vx: vx + jitter() * spread * 0.6, vy: vy * CGFloat.random(in: 0.8...1.2),
                age: -0.1 * Double(i), life: life * Double.random(in: 0.85...1.15),
                rot: CGFloat.random(in: 0...(2 * .pi)), size: size * CGFloat.random(in: 0.85...1.15),
                grav: grav, text: text))
        }
    }

    /// Particles in a ring, flying outwards.
    func emitRing(_ type: Particle.ParticleType, count: Int, r: CGFloat = 1, speed: CGFloat = 0.4, life: Double = 0.9) {
        wake()
        for i in 0..<count {
            let angle = 2 * .pi * CGFloat(i) / CGFloat(count)
            particles.append(Particle(type: type, x: 0.75 * r * cos(angle), y: 0.75 * r * sin(angle),
                                      vx: speed * cos(angle), vy: speed * sin(angle),
                                      age: 0, life: life, rot: angle, size: 0.16))
        }
    }

    /// Particles rising from above the body, one after another. A "z" drifts
    /// off to the right as it goes.
    func emit(_ type: Particle.ParticleType, count: Int) {
        wake()
        let drifts: CGFloat = type == .z ? 1 : 0
        for i in 0..<count {
            particles.append(Particle(
                type: type,
                x: 0.9 * CGFloat.random(in: -0.5...0.5) + 0.55 * drifts,
                y: -0.7 - CGFloat.random(in: 0...0.2),
                vx: 0.28 * CGFloat.random(in: -0.5...0.5) + 0.14 * drifts,
                vy: -(0.34 + CGFloat.random(in: 0...0.24)),
                age: -0.18 * Double(i), life: 1.6 + Double.random(in: 0...0.6),
                rot: CGFloat.random(in: 0...(2 * .pi)), size: 0.15 + CGFloat.random(in: 0...0.08)))
        }
    }

    // MARK: - A step

    /// Advance by an explicit delta. Pair it with `frameDelta(at:)` so the
    /// delta and the draw clock come from the same `CACurrentMediaTime()`
    /// reading; tests call it directly to drive the simulation deterministically.
    public func update(dt: Double) {
        let now = clock()
        isUpdating = true
        runDueActions(now: now)
        runTweens(now: now)
        let t = CGFloat(now - t0)
        aim(at: t, now: now)
        settleBody(at: t, dt: dt)
        ease(over: dt)
        blinkIfDue(now: now)
        // An emote's eyes give way, to the permanent ones if there are any.
        if eyeOverride != nil && now > eyeOverrideUntil {
            eyeOverride = permanentEye
            if permanentEye != nil { eyeOverrideUntil = .greatestFiniteMagnitude }
        }
        giveOffAmbient(now: now)
        for i in particles.indices { particles[i].age += dt }
        particles.removeAll { $0.age >= $0.life }
        springSlot(over: CGFloat(dt))
        lastTime = now
        isUpdating = false
        stepsSinceWake += 1
        frameDemand = demand(at: now)
    }

    /// Each tween at its leg's eased value; a finished leg starts the next,
    /// and the last releases the property.
    private func runTweens(now: Double) {
        let ms = now * 1000
        for key in tweens.keys {
            guard var tween = tweens[key] else { continue }
            let leg = tween.keys[tween.keyIndex]
            let p = min(1, max(0, CGFloat(ms - tween.startTime) / leg.duration))
            pose[keyPath: key.keyPath] = tween.from + (leg.target - tween.from) * leg.ease(p)
            guard p >= 1 else {
                tweens[key] = tween
                continue
            }
            tween.from = leg.target
            tween.keyIndex += 1
            tween.startTime = ms
            if tween.keyIndex < tween.keys.count {
                tweens[key] = tween
            } else {
                tweens.removeValue(forKey: key)
                locks.remove(key)
                tween.onComplete?()
            }
        }
    }

    /// Where the eyes and the body want to be: after the pointer, partly
    /// turned towards the state's own look, scanning, dozing or reeling.
    private func aim(at t: CGFloat, now: Double) {
        var yawTarget = 0.62 * lookX, pitchTarget = 0.5 * lookY
        if let fixed = cfg.look {
            yawTarget = 0.35 * yawTarget + 0.55 * fixed.x
            pitchTarget = 0.3 * pitchTarget + 0.5 * fixed.y
        }
        if cfg.scans {
            yawTarget = 0.5 * sin(1.9 * t)
            pitchTarget = -0.06
        }
        switch state {
        case .sleeping: (yawTarget, pitchTarget) = (0, -0.14)
        case .dizzy: yawTarget = 0.22 * sin(7 * t)
        default: break
        }
        tgYaw = yawTarget
        tgPitch = pitchTarget
        tgTilt = cfg.tilt
        // It sways as it waves.
        if now > waveStart && now < waveUntil {
            tgTilt = -0.05 + 0.06 * sin(2 * .pi * 0.9 * CGFloat(now - waveStart))
        }
    }

    /// A bounce for an approval, and a breath while asleep.
    private func settleBody(at t: CGFloat, dt: Double) {
        let bounce = cfg.bounces ? -0.06 * abs(sin(3.6 * t)) : 0
        if !locks.contains(.oy) { oy = eased(oy, to: bounce, CGFloat(1 - pow(0.002, dt))) }
        let breath = cfg.breathes ? 0.03 * sin(1.4 * t) : 0
        tgSy = 1 + breath
        tgSx = 1 - 0.57 * breath
    }

    /// Everything not under a tween eases to its target, and the colour to the state's.
    private func ease(over dt: Double) {
        let toward = CGFloat(1 - pow(0.006, dt)), settle = CGFloat(1 - pow(0.002, dt))
        let pairs: [(BotProp, CGFloat, CGFloat)] = [(.yaw, tgYaw, toward), (.pitch, tgPitch, toward), (.tilt, tgTilt, settle),
                                                   (.sy, tgSy, settle), (.sx, tgSx, settle), (.es, tgEs, settle)]
        for (property, target, rate) in pairs where !locks.contains(property) {
            pose[keyPath: property.keyPath] = eased(pose[keyPath: property.keyPath], to: target, rate)
        }
        let k = CGFloat(1 - pow(0.004, dt))
        col = (col.0 + (colT.0 - col.0) * k, col.1 + (colT.1 - col.1) * k, col.2 + (colT.2 - col.2) * k)
        if abs(col.0 - colT.0) + abs(col.1 - colT.1) + abs(col.2 - colT.2) < 0.002 { col = colT }
    }

    /// Every 3 to 6.5 s, unless asleep or dizzy; one blink in eight or so is a double.
    private func blinkIfDue(now: Double) {
        guard now > nextBlink else { return }
        if state != .sleeping && state != .dizzy {
            blink()
            if Double.random(in: 0...1) < 0.12 { after(0.34) { $0.blink() } }
        }
        nextBlink = now + 3 + Double.random(in: 0...3.5)
    }

    /// A "z" while asleep, a drop of sweat half the time at the limit: every 1.8 s.
    private static let ambientEvery = 1.8

    private func giveOffAmbient(now: Double) {
        guard now - lastAmbient > Self.ambientEvery else { return }
        lastAmbient = now
        if cfg.zz { emit(.z, count: 1) }
        if cfg.sweat && Double.random(in: 0...1) < 0.5 { emit(.sweat, count: 1) }
    }

    /// The slot's spring: a quarter-second period, a little underdamped, so it clacks shut.
    private func springSlot(over dt: CGFloat) {
        let omega: CGFloat = 2 * .pi / 0.25, zeta: CGFloat = 0.6
        slotHVel += (omega * omega * (slotHTarget - slotH) - 2 * zeta * omega * slotHVel) * dt
        slotH = max(0, slotH + slotHVel * dt)
        if abs(slotHTarget - slotH) < Self.settledGap && abs(slotHVel) < Self.settledGap {
            slotH = slotHTarget
            slotHVel = 0
        }
    }

    /// Exponential smoothing that arrives: see `settledGap`.
    private func eased(_ value: CGFloat, to target: CGFloat, _ k: CGFloat) -> CGFloat {
        let v = value + (target - value) * k
        return abs(target - v) < Self.settledGap ? target : v
    }

    /// What the picture needs next, given everything that can move it.
    private func demand(at now: Double) -> FrameDemand {
        // The size is changing under a spring (the island opening): each
        // frame is a new picture, and the verdict below depends on the size.
        defer { steppedR = drawnR }
        guard stepsSinceWake >= 2, drawnR > 0, drawnR == steppedR, let design else { return .display }

        // In flight.
        if !tweens.isEmpty || !particles.isEmpty { return .display }
        if now < waveUntil || emoteProgress(at: now) != nil { return .display }
        if slotH != slotHTarget || slotHVel != 0 { return .display }
        if yaw != tgYaw || pitch != tgPitch || tilt != tgTilt || es != tgEs || sx != tgSx || sy != tgSy { return .display }
        if oy != 0 || col != colT || memory.isSettling { return .display }

        // Moving for as long as the state lasts.
        if cfg.scans || cfg.bounces || cfg.breathes || state == .dizzy { return .display }
        let eye = eyeOverride ?? cfg.eye
        if eye == .spiral || eye == .star { return .display }
        if StateCueRenderer.isAnimated(state: state, cue: cue, R: drawnR, morph: morph,
                                       ringLoopsOutside: ringLoopsOutside) { return .display }
        if case .dots = badge, cue == .glow, badgeS > 0.01, morph < 0.25 { return .display }

        // The buddy's own idle motion, if it has one.
        let rate = design.restRate(R: drawnR, tint: tint)
        if rate > 0 { return .drifting(at: rate) }

        // Still, until the next thing the clock brings.
        var until = nextBlink
        if let due = scheduled.map(\.dueAt).min() { until = min(until, due) }
        if eyeOverride != nil, eyeOverrideUntil < .greatestFiniteMagnitude { until = min(until, eyeOverrideUntil) }
        if cfg.zz || cfg.sweat { until = min(until, lastAmbient + Self.ambientEvery) }
        return .rest(until: until)
    }

    // MARK: - Scheduling

    /// Runs `run` after `delay` seconds, driven by `update(dt:)` rather than by
    /// the main queue — so it cannot fire while the engine is paused, and a
    /// `group` can cancel it.
    public func after(_ delay: Double, group: ActionGroup? = nil, _ run: @escaping (BotEngine) -> Void) {
        scheduled.append(ScheduledAction(dueAt: clock() + delay, group: group, run: run))
        wake()
    }

    /// Drops every pending action in `group`.
    public func cancel(_ group: ActionGroup) {
        scheduled.removeAll { $0.group == group }
    }

    /// Drops every pending action. For tests that need a buddy with nothing in flight.
    func cancelAllActions() {
        scheduled.removeAll()
    }

    private func runDueActions(now: Double) {
        guard !scheduled.isEmpty else { return }
        // Snapshot and clear the due ones first, so an action that schedules
        // another does not have it run in this same pass.
        let due = scheduled.filter { $0.dueAt <= now }
        guard !due.isEmpty else { return }
        scheduled.removeAll { $0.dueAt <= now }

        for action in due.sorted(by: { $0.dueAt < $1.dueAt }) {
            guard now - action.dueAt <= Self.staleActionGrace else { continue }
            action.run(self)
        }
    }

    // MARK: - Tweens

    /// Runs `property` through `keys`, holding it until the last one lands.
    public func anim(_ key: BotProp, keys: [TweenKey], onComplete: (() -> Void)? = nil) {
        tweens[key] = Tween(property: key, keys: keys, from: pose[keyPath: key.keyPath],
                            startTime: clock() * 1000, onComplete: onComplete)
        locks.insert(key)
        wake()
    }

    /// The same, written as (target, milliseconds, curve) legs.
    public func anim(_ key: BotProp, _ legs: [(CGFloat, CGFloat, (CGFloat) -> CGFloat)]) {
        anim(key, keys: legs.map { TweenKey(target: $0.0, duration: $0.1, ease: $0.2) })
    }

    /// A state's tint is taken at once and smoothed as it is drawn; its tilt eased to.
    private func setTarget(key: BotProp, value: CGFloat) {
        guard !locks.contains(key) else { return }
        switch key {
        case .tint: tint = value
        case .tilt: tgTilt = value
        default: break
        }
    }

    /// A colour's red, green and blue.
    static func components(_ color: CGColor) -> (CGFloat, CGFloat, CGFloat) {
        guard let parts = color.components, parts.count >= 3 else { return (1, 1, 1) }
        return (parts[0], parts[1], parts[2])
    }
}
