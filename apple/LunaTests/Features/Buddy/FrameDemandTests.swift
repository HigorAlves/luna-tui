import Testing
import SwiftUI
import AppKit
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The closed island sat at 13 % of a core with nothing happening. The canvas
/// committed a frame every display refresh whether or not the picture had
/// changed, and a frame costs the same whatever is in it: stopping the clock
/// measured 0.6 %.
///
/// What these tests pin: the engine says how often its picture needs
/// redrawing, never claims rest while anything on it still moves, and any
/// command or input wakes it at once.
@MainActor
@Suite(.tags(.heavy))
struct FrameDemandTests {

    /// The closed island's canvas: R is 0.3 of it, so the buddy's 10 pt radius.
    private static let compact: CGFloat = 34
    /// The rail's canvas, R = 24.
    private static let rail: CGFloat = 80

    /// A buddy with nothing in flight: no blink due, no tween, no particle.
    /// A state's entrance (a blink, a roll, a spark) runs on the real clock,
    /// which a test cannot fast-forward, so it is cleared instead.
    private func quiet(_ id: BuddyID, state: BotState = .idle, cue: StateCue = .none,
                       size: CGFloat = FrameDemandTests.compact) -> BotEngine {
        let e = BuddyRendering.engine(id, state: state, cue: cue)
        e.nextBlink = CACurrentMediaTime() + 600
        e.tweens.removeAll()
        e.locks.removeAll()
        e.particles.removeAll()
        e.cancelAllActions()
        e.eyeOverride = nil
        e.lastAmbient = CACurrentMediaTime() + 600
        settle(e, size: size)
        return e
    }

    /// Steps until smoothing has landed, drawing along the way as the island
    /// does — a painter's eased values only move when they are drawn.
    private func settle(_ e: BotEngine, size: CGFloat = FrameDemandTests.compact) {
        for i in 0..<240 {
            e.update(dt: 1.0 / 60)
            if i == 0 || i == 120 || i == 238 { _ = BuddyRendering.image(of: e, size: size) }
        }
        e.update(dt: 1.0 / 60)
    }

    private func isResting(_ e: BotEngine) -> Bool {
        if case .rest = e.frameDemand { return true }
        return false
    }

    // MARK: What needs a frame

    @Test(arguments: [BuddyID.luna, .miso, .hoot, .sprout, .chip, .pixel, .bruk])
    func aStillBuddyRestsUntilItsNextBlink(_ id: BuddyID) {
        let e = quiet(id)
        #expect(e.frameDemand == .rest(until: e.nextBlink), "\(id)")
    }

    @Test(arguments: [BuddyID.wisp, .ember, .sol, .kai, .memo])
    func aBuddyThatDriftsKeepsASlowBeat(_ id: BuddyID) {
        let e = quiet(id)
        guard case .ambient(let interval) = e.frameDemand else {
            Issue.record("\(id) drifts with time alone, got \(e.frameDemand)")
            return
        }
        #expect(interval <= 1.0 / 10, "\(id): never slower than ten a second")
        #expect(interval >= 1.0 / 30, "\(id): past thirty a second it is simply every frame")
    }

    /// The beat follows the size: the same drift covers more points on the
    /// rail, so it needs more frames there to stay under a visible step.
    @Test func aBiggerBuddyNeedsAFasterBeat() {
        guard case .ambient(let small) = quiet(.wisp).frameDemand,
              case .ambient(let big) = quiet(.wisp, size: Self.rail).frameDemand else {
            Issue.record("Wisp drifts at both sizes")
            return
        }
        #expect(big < small)
        #expect(quiet(.ember, size: 160).frameDemand == .display, "a flame this big moves too far between slow frames")
    }

    @Test(arguments: [BotState.working, .thinking, .searching, .approval, .question, .dizzy])
    func aMovingRingNeedsEveryFrame(_ state: BotState) {
        #expect(quiet(.luna, state: state, cue: .ringPip).frameDemand == .display, "\(state)")
    }

    @Test(arguments: [BotState.finished, .error])
    func aSolidRingLetsAStillBuddyRest(_ state: BotState) {
        #expect(isResting(quiet(.luna, state: state, cue: .ringPip)), "\(state)")
    }

    /// The pip's dots only show once the pip is big enough to carry a symbol.
    @Test func thePipsDotsCountOnlyWhereTheyAreDrawn() {
        #expect(isResting(quiet(.luna, state: .working, cue: .pip)), "no dots at the closed island's size")
        #expect(quiet(.luna, state: .working, cue: .pip, size: Self.rail).frameDemand == .display)
    }

    @Test func aStateThatMovesTheBodyNeedsEveryFrame() {
        #expect(quiet(.luna, state: .searching).frameDemand == .display, "it scans")
        #expect(quiet(.luna, state: .approval).frameDemand == .display, "it bounces")
        #expect(quiet(.luna, state: .sleeping).frameDemand == .display, "its z's float")
    }

    // MARK: Waking

    @Test func aCommandWakesARestingEngine() {
        let commands: [(String, (BotEngine) -> Void)] = [
            ("blink", { $0.blink() }), ("wave", { $0.wave() }), ("greet", { $0.greet() }),
            ("emote", { $0.triggerEmote(.happy) }), ("emit", { $0.emit(.heart, count: 1) }),
            ("after", { $0.after(0.1) { _ in } }), ("state", { $0.setState(.working) }),
            ("gulp", { $0.gulp() }), ("slap", { $0.slap() }),
        ]
        for (name, run) in commands {
            let e = quiet(.luna)
            var seen: [FrameDemand] = []
            e.onFrameDemandChange = { seen.append($0) }
            run(e)
            #expect(e.frameDemand == .display, "\(name)")
            #expect(seen == [.display], "\(name): told once")
        }
    }

    @Test func anInputThatChangesWakesItAndTheSameValueDoesNot() {
        let inputs: [(String, (BotEngine) -> Void, (BotEngine) -> Void)] = [
            ("gaze", { $0.lookX = 0.7 }, { $0.lookX = $0.lookX }),
            ("overhang", { $0.particleOverhang = 40 }, { $0.particleOverhang = $0.particleOverhang }),
            ("cue", { $0.cue = .ringPip }, { $0.cue = $0.cue }),
            ("buddy", { $0.buddy = .miso }, { $0.buddy = $0.buddy }),
            ("tint", { $0.tintBody = true }, { $0.tintBody = $0.tintBody }),
            ("mouth", { $0.slotHTarget = 0.2 }, { $0.slotHTarget = $0.slotHTarget }),
            ("eye scale", { $0.tgEs = 1.08 }, { $0.tgEs = $0.tgEs }),
            ("morph", { $0.morph = 0.5 }, { $0.morph = $0.morph }),
        ]
        for (name, change, same) in inputs {
            let e = quiet(.luna)
            same(e)
            #expect(isResting(e), "\(name): the canvas feeds every input each tick; an unchanged one is not news")
            change(e)
            #expect(e.frameDemand == .display, "\(name)")
        }
    }

    /// Far from the island the pointer's every move shifts the gaze by a
    /// hair. Following it would keep the buddy at full rate whenever the
    /// mouse is in use, to move its eyes by less than a tenth of a point.
    @Test func aChangeOfGazeTooSmallToSeeDoesNotWakeIt() {
        let e = quiet(.luna)
        let step = BotEngine.gazeStep(R: e.drawnR)
        #expect(step > 0.02 && step <= 0.05, "about a tenth of a point at the closed island's size")
        e.look(x: e.lookX + step * 0.9, y: e.lookY - step * 0.9)
        #expect(isResting(e))
        e.look(x: e.lookX + step * 1.5, y: e.lookY)
        #expect(e.frameDemand == .display)
        #expect(BotEngine.gazeStep(R: 24) < step, "a bigger buddy's eyes move further for the same gaze")
    }

    @Test func theEyesFollowThePointerThenRestExactlyOnTarget() {
        let e = quiet(.luna)
        e.lookX = 0.8
        e.lookY = -0.4
        settle(e)
        #expect(e.yaw == e.tgYaw && e.pitch == e.tgPitch,
                "smoothing lands on its target instead of creeping up on it forever")
        #expect(isResting(e))
    }

    @Test func aSteadyDemandIsAnnouncedOnce() {
        for id in [BuddyID.luna, .wisp] {
            let e = quiet(id)
            var changes = 0
            e.onFrameDemandChange = { _ in changes += 1 }
            for _ in 0..<120 { e.update(dt: 1.0 / 20) }
            #expect(changes == 0, "\(id): an observer per step would redraw the island for nothing")
        }
    }

    // MARK: The schedule

    @Test func aRestingScheduleTicksNowThenWhenRestEndsWithNothingBetween() {
        let start = Date()
        let schedule = BuddyFrameSchedule(demand: .rest(until: CACurrentMediaTime() + 3), paused: false)
        let dates = Array(schedule.entries(from: start, mode: .normal).prefix(5))
        #expect(dates.first == start, "the step that follows a change of schedule still runs")
        #expect(abs(dates[1].timeIntervalSince(start) - 3) < 0.05, "nothing runs in between")
        // Past the end it keeps coming, every refresh, until a step changes
        // the demand: see `aRestEndsInARealTimeline`.
        #expect(dates.count == 5)
        for (a, b) in zip(dates.dropFirst(), dates.dropFirst(2)) { #expect(abs(b.timeIntervalSince(a) - 1.0 / 60) < 0.001) }
    }

    @Test func aRestThatIsAlreadyOverStillTicksInTheFuture() {
        let start = Date()
        let schedule = BuddyFrameSchedule(demand: .rest(until: CACurrentMediaTime() - 10), paused: false)
        let dates = Array(schedule.entries(from: start, mode: .normal).prefix(3))
        #expect(dates.count == 3 && dates[1] > start)
    }

    /// The schedule on paper is not the schedule SwiftUI runs. A
    /// `TimelineView` does not deliver the last entry of a schedule that ends,
    /// so a rest that ended there never ended: a buddy at rest stopped
    /// blinking until something else woke it. Hosted in a window, as the
    /// island hosts it.
    @Test func aRestEndsInARealTimeline() async throws {
        let ticks = TickLog()
        let start = Date()
        let schedule = BuddyFrameSchedule(demand: .rest(until: CACurrentMediaTime() + 0.4), paused: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 8, height: 8), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TimelineProbe(schedule: schedule, ticks: ticks))
        window.orderFrontRegardless()
        defer { window.close() }
        // The timeline says the rest has ended at 0.4 s; it gets 3 s to say so.
        let limit = Date().addingTimeInterval(3)
        while Date() < limit, !ticks.dates.contains(where: { $0.timeIntervalSince(start) >= 0.38 }) {
            try await Task.sleep(for: .milliseconds(20))
        }

        let seconds = ticks.dates.map { $0.timeIntervalSince(start) }
        #expect(seconds.contains { $0 >= 0.38 }, "the rest ended and the timeline said so; ticks at \(seconds.prefix(6))")
        #expect(!seconds.contains { $0 > 0.1 && $0 < 0.3 }, "and nothing ran while it rested")
    }

    private final class TickLog { var dates: [Date] = [] }

    private struct TimelineProbe: View {
        let schedule: BuddyFrameSchedule
        let ticks: TickLog
        var body: some View {
            TimelineView(schedule) { timeline in
                Color.clear.onChange(of: timeline.date, initial: true) { _, date in ticks.dates.append(date) }
            }
        }
    }

    @Test func anAmbientScheduleBeatsAtItsInterval() {
        let start = Date()
        let schedule = BuddyFrameSchedule(demand: .ambient(interval: 0.1), paused: false)
        let dates = Array(schedule.entries(from: start, mode: .normal).prefix(4))
        #expect(dates.count == 4)
        for (a, b) in zip(dates, dates.dropFirst()) { #expect(abs(b.timeIntervalSince(a) - 0.1) < 0.001) }
    }

    @Test func aDisplayScheduleKeepsComingAndAPausedOneDrawsOnce() {
        let start = Date()
        let live = Array(BuddyFrameSchedule(demand: .display, paused: false).entries(from: start, mode: .normal).prefix(6))
        #expect(live.count == 6)
        #expect((live.last?.timeIntervalSince(start) ?? 1) < 0.2, "every refresh, not a slow beat")
        for demand in [FrameDemand.display, .ambient(interval: 0.05), .rest(until: CACurrentMediaTime() + 1)] {
            let paused = Array(BuddyFrameSchedule(demand: demand, paused: true).entries(from: start, mode: .normal).prefix(5))
            #expect(paused == [start], "hidden: one picture, then nothing")
        }
    }

    @Test func aDriftTooFastForASlowBeatIsEveryFrame() {
        #expect(FrameDemand.drifting(at: 45) == .display)
        #expect(FrameDemand.drifting(at: 20) == .ambient(interval: 1.0 / 20))
        #expect(FrameDemand.drifting(at: 2) == .ambient(interval: 1.0 / 10), "never slower than ten a second")
    }

    // MARK: Rest is safe

    /// The promise behind `.rest`: whatever the buddy, state, cue and size,
    /// the picture is the same whenever it is drawn.
    @Test(arguments: BuddyID.allCases)
    func aRestingPictureDoesNotChangeWithTime(_ id: BuddyID) throws {
        var rested = 0
        let looks: [(StateCue, CGFloat)] = [(.none, Self.compact), (.ringPip, Self.compact),
                                            (.ringPip, Self.rail), (.glow, Self.rail)]
        for state in BotState.allCases {
            for (cue, size) in looks {
                let e = quiet(id, state: state, cue: cue, size: size)
                guard isResting(e) else { continue }
                rested += 1
                let t = CACurrentMediaTime()
                let a = try #require(BuddyRendering.image(of: e, size: size, at: t))
                let b = try #require(BuddyRendering.image(of: e, size: size, at: t + 0.37))
                let c = try #require(BuddyRendering.image(of: e, size: size, at: t + 3.1))
                let pa = BuddyRendering.pixels(a).bytes
                #expect(pa == BuddyRendering.pixels(b).bytes && pa == BuddyRendering.pixels(c).bytes,
                        "\(id) \(state) \(cue) at \(size) claims rest but its picture moves")
            }
        }
        if [BuddyID.luna, .miso, .hoot, .sprout, .bruk].contains(id) { #expect(rested > 0) }
    }
}
