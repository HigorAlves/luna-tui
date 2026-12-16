import Foundation
import CoreGraphics

/// The file drop's stage and clock, in the open island's points (640 × 176).
///
/// Times are seconds on the drop's own timeline, with the drop at 2.145: the
/// drag counts as the 0.44 s before it however long it really lasts, and
/// after the drop the timeline runs with the wall clock.
public enum DropScene: Sendable {
    /// The card everything happens on.
    public static let card = CGRect(x: 10, y: 42, width: 620, height: 124)
    public static let cardRadius: CGFloat = 20
    /// Where the buddy waits, and the stretch of the card it follows a file along.
    public static let rest = CGPoint(x: 140, y: 104)
    static let follow: ClosedRange<Double> = 60...580
    /// Where the drop zone's words start.
    public static let words = CGPoint(x: 196, y: 94)
    /// The bar, right of the buddy, which takes the file its own way (`DropMoments`).
    public static let bar = (start: 300.0, end: 590.0, y: 118.0)
    /// The buddy catches a file this close, moving slower than this; past
    /// `letGo` it loses it again.
    static let catchWithin = 60.0, slowEnough = 180.0, letGo = 90.0

    public static let drop = 2.145
    /// The buddy and the file glide back to the rest spot before its take.
    public static let glide = 0.385
    /// The take (`DropTimes`: drop → prog0).
    static let take = 1.21
    public static let progressStarts = drop + glide + take
    static let barAppears = progressStarts - 0.25
    /// The drop zone's border and words fade from here.
    static let zoneFades = 3.168
    /// How much of the timeline the drag is.
    static let dragLead = 0.44
    /// The simulation's step: fine enough for its springs at any frame rate.
    static let step = 1.0 / 240

    /// How full the bar is `u` of the way through the upload: quickly to
    /// 60 %, steadily to 92 %, then a last push.
    static func fill(_ u: Double) -> Double {
        switch u {
        case ..<0.40: 0.60 * Ease.out(u / 0.40)
        case ..<0.85: 0.60 + 0.32 * Ease.inOut((u - 0.40) / 0.45)
        default: 0.92 + 0.08 * Ease.easeIn((u - 0.85) / 0.15)
        }
    }

    /// The bar at time `t`, for an upload that runs from `start` to `end`.
    public static func progress(at t: Double, from start: Double, to end: Double) -> Double {
        t < start ? 0 : fill(Ease.seg(t, start, end))
    }
}

/// A file dragged over the island, then dropped. Before the drop it works out
/// where the buddy is as it follows the file; from the drop on it keeps the
/// clock the bar, the words and the choices follow. The buddy's own take
/// after the drop is its moment's (`DropMoments`). `UploadCanvasView` draws both.
@MainActor
public final class UploadSequenceEngine {
    public static let shared = UploadSequenceEngine()

    /// What the canvas draws at one time.
    public struct Frame {
        public init() {}
        public var t = 0.0
        public var cursor = CGPoint(x: 600, y: 280)
        /// Before the drop: the buddy following the file, the small hop as it
        /// catches it, its lean into its own speed, and where it looks.
        public var buddy = DropScene.rest
        public var hop = 0.0, tilt = 0.0
        public var look = CGPoint.zero
        /// It has the file: its eyes go wide.
        public var caught = false
        /// The drop zone, lit while a file is over it, then fading out.
        public var zoneLit = false
        public var zoneAlpha = 1.0, wordsAlpha = 1.0
        public var barReveal = 0.0, barAlpha = 0.0, progress = 0.0
        /// The bar's finish: a flash of green, then a tick.
        public var flash = 0.0, check = 0.0
        /// The card's green glow, from below.
        public var greenWash = 0.0
        public var choicesAlpha = 0.0
        public var progressEnds = DropScene.progressStarts + 2.4
    }

    /// How long the upload's bar takes; `FileDropHandler` sets it at the drop.
    public var uploadDuration = 2.4
    public var progressEnds: Double { DropScene.progressStarts + uploadDuration }
    /// The buddy's success plays for 0.7 s, then it moves over to the choices.
    private var backAt: Double { progressEnds + 0.70 }
    private var choicesSettle: Double { progressEnds + 1.20 }

    public private(set) var isActive = false
    /// Where the buddy and the cursor were when the file was dropped.
    public private(set) var dropBuddy = DropScene.rest
    public private(set) var dropCursor = CGPoint(x: DropScene.rest.x, y: DropScene.rest.y - 60)
    public var isDropped: Bool { droppedAt != nil }

    /// The wall clock's reading at the drag's start, and at the drop.
    private var draggedAt = 0.0
    private var droppedAt: Double?

    // The drag, simulated up to `simulated` on the timeline.
    private var simulated = 0.0
    private var x = Spring(value: DropScene.rest.x)
    private var y = Spring(value: DropScene.rest.y)
    private var lean = 0.0
    private var caught = false
    private var caughtAt: Double?

    /// The pointer, in the island's points, and how fast it was going.
    public private(set) var cursor = CGPoint(x: 600, y: 280)
    private var cursorSeen = 0.0
    private var cursorSpeed = 0.0

    // MARK: - A drag, a drop

    /// A file came over the island: the sequence starts, the buddy at rest.
    public func enterZone(x: CGFloat, y: CGFloat) {
        let now = Date.timeIntervalSinceReferenceDate
        cursor = CGPoint(x: x, y: y)
        cursorSeen = now
        cursorSpeed = 0
        self.x = Spring(value: DropScene.rest.x)
        self.y = Spring(value: DropScene.rest.y)
        lean = 0
        caught = false
        caughtAt = nil
        simulated = DropScene.drop - DropScene.dragLead
        draggedAt = now
        droppedAt = nil
        isActive = true
    }

    public func updateCursor(x: CGFloat, y: CGFloat) {
        let now = Date.timeIntervalSinceReferenceDate
        let next = CGPoint(x: x, y: y)
        if now - cursorSeen > 0.001 {
            cursorSpeed = hypot(next.x - cursor.x, next.y - cursor.y) / (now - cursorSeen)
        }
        cursor = next
        cursorSeen = now
    }

    /// The file left the island. The island stays open, and so does the sequence.
    public func exitZone() {}

    /// The file was let go of: the timeline jumps to the drop, however long
    /// the drag was, and runs on from there.
    public func performDrop(uploadDuration duration: Double) {
        uploadDuration = duration
        droppedAt = Date.timeIntervalSinceReferenceDate
        dropBuddy = CGPoint(x: x.value, y: y.value)
        dropCursor = cursor
    }

    public func deactivate() {
        isActive = false
        droppedAt = nil
    }

    // MARK: - The timeline

    /// Where on the timeline `date` falls.
    func tRef(at date: Date) -> Double {
        guard isActive else { return 0 }
        let now = date.timeIntervalSinceReferenceDate
        if let droppedAt { return DropScene.drop + max(0, now - droppedAt) }
        return DropScene.drop - DropScene.dragLead + max(0, now - draggedAt)
    }

    /// The buddy's moment's own time at timeline time `t`: as is before the
    /// drop, held at the drop during the glide back, then shifted by the glide.
    public func momentTime(_ t: Double) -> CGFloat {
        guard isDropped else { return CGFloat(t) }
        return CGFloat(t < DropScene.drop + DropScene.glide ? DropScene.drop : t - DropScene.glide)
    }

    public func frame(at date: Date) -> Frame {
        guard isActive else { return Frame() }
        let now = tRef(at: date)
        var frame = Frame()
        frame.t = now
        frame.cursor = cursor
        frame.progressEnds = progressEnds

        // However long the drag, the timeline reads as just before the drop.
        let t = isDropped ? now : min(now, DropScene.drop - DropScene.step)
        if !isDropped {
            simulate(until: now)
            frame.buddy = CGPoint(x: x.value, y: y.value)
            frame.tilt = lean
            frame.caught = caught
            // On the clamped timeline, as it always was: a catch later than
            // the drag's first 0.4 s comes after it, and does not hop.
            frame.hop = caughtAt.map { -5 * sin(.pi * Ease.seg(t, $0, $0 + 0.15)) } ?? 0
            frame.look = CGPoint(x: min(1, max(-1, (cursor.x - x.value) / 200)),
                                 y: min(1, max(-1, (cursor.y + 10 - y.value) / 150)))
        }
        frame.zoneLit = t < DropScene.zoneFades
        frame.zoneAlpha = 1 - Ease.seg(t, DropScene.zoneFades, DropScene.zoneFades + 0.20)
        // The words make way for a buddy that has followed the file over them.
        frame.wordsAlpha = frame.zoneAlpha * (!isDropped && x.value > DropScene.words.x - 40 ? 0.25 : 1)
        let barLeaves = 1 - Ease.seg(t, backAt, backAt + 0.20)
        frame.barReveal = Ease.out(Ease.seg(t, DropScene.barAppears, DropScene.barAppears + 0.25)) * barLeaves
        frame.barAlpha = Ease.seg(t, DropScene.barAppears + 0.05, DropScene.barAppears + 0.25) * barLeaves
        frame.progress = DropScene.progress(at: t, from: DropScene.progressStarts, to: progressEnds)

        let done = t >= progressEnds
        frame.flash = done ? sin(.pi * Ease.seg(t, progressEnds, progressEnds + 0.30)) : 0
        frame.check = done ? Ease.backOvershoot(Ease.seg(t, progressEnds, progressEnds + 0.25), Ease.Overshoot.greeting) : 0
        // Lit while a file is over the zone; then growing with the upload,
        // bursting as it ends, and gone once the choices are up.
        var uploadGlow = 0.0
        if t >= DropScene.progressStarts {
            let burst = done ? 0.20 * sin(.pi * Ease.seg(t, progressEnds, progressEnds + 0.40)) : 0
            uploadGlow = (0.50 * frame.progress + burst) * (1 - Ease.seg(t, choicesSettle, choicesSettle + 0.60))
        }
        frame.greenWash = max(frame.zoneLit ? 0.22 : 0, uploadGlow)
        frame.choicesAlpha = Ease.seg(t, backAt + 0.15, choicesSettle)
        return frame
    }

    // MARK: - The drag

    private func simulate(until t: Double) {
        while simulated < t - 1e-10 {
            let dt = min(DropScene.step, t - simulated)
            follow(over: dt)
            simulated += dt
        }
    }

    /// The buddy follows the file along the card. Once it has caught it —
    /// close, and not flying past — it follows more tightly, until the file
    /// gets too far away.
    private func follow(over dt: Double) {
        let distance = hypot(cursor.x - x.value, cursor.y + 14 - y.value)
        if !caught, distance < DropScene.catchWithin, cursorSpeed < DropScene.slowEnough {
            caught = true
            caughtAt = simulated
        } else if caught, distance > DropScene.letGo {
            caught = false
        }
        let target = min(max(cursor.x, DropScene.follow.lowerBound), DropScene.follow.upperBound)
        let (response, damping) = caught ? (0.18, 0.75) : (0.35, 0.70)
        x.pull(toward: target, response: response, damping: damping, over: dt)
        y.pull(toward: DropScene.rest.y, response: response, damping: damping, over: dt)
        // It leans into its own speed, eased so the lean never jumps.
        let wanted = min(0.18, max(-0.18, x.velocity * 0.0015))
        lean += (wanted - lean) * (1 - pow(0.0005, dt))
    }

    /// A damped spring: `response` is its period in seconds, `damping` how
    /// soon it settles (1 without overshoot).
    private struct Spring {
        var value: Double
        var velocity = 0.0

        mutating func pull(toward target: Double, response: Double, damping: Double, over dt: Double) {
            let stiffness = pow(2 * .pi / response, 2)
            velocity += (stiffness * (target - value) - 2 * damping * sqrt(stiffness) * velocity) * dt
            value += velocity * dt
        }
    }
}
