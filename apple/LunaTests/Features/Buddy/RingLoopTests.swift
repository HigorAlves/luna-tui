import Testing
import LunaDesign
import SwiftUI
import AppKit
import QuartzCore
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// A working session kept the closed island at 20 % of a core for hours: the
/// ring's arc turns, so the canvas drew a frame every refresh to turn it. An
/// arc turning on a fixed band is a rotation, and Core Animation rotates for
/// nothing — in the window server, with the app asleep.
///
/// What these tests pin: with the ring handed over, the engine leaves it out
/// of its picture and rests; the band Core Animation is masked by is the band
/// the canvas painted; and the pattern and its speed are the canvas's own.
@MainActor
struct RingLoopTests {

    private static let compact: CGFloat = 34

    /// A buddy with nothing in flight, as `FrameDemandTests` makes one, whose
    /// host turns the ring.
    private func hosted(_ id: BuddyID, state: BotState, cue: StateCue = .ringPip, size: CGFloat = RingLoopTests.compact) -> BotEngine {
        let e = BuddyRendering.engine(id, state: state, cue: cue)
        e.ringLoopsOutside = true
        e.nextBlink = CACurrentMediaTime() + 600
        e.tweens.removeAll()
        e.locks.removeAll()
        e.particles.removeAll()
        e.cancelAllActions()
        e.eyeOverride = nil
        e.lastAmbient = CACurrentMediaTime() + 600
        for i in 0..<240 {
            e.update(dt: 1.0 / 60)
            if i == 0 || i == 120 || i == 238 { _ = BuddyRendering.image(of: e, size: size) }
        }
        e.update(dt: 1.0 / 60)
        return e
    }

    // MARK: The engine lets go of the ring

    @Test(arguments: [BotState.working, .thinking])
    func aBuddyWhoseRingIsTurnedElsewhereRests(_ state: BotState) {
        let e = hosted(.luna, state: state)
        guard case .rest = e.frameDemand else {
            Issue.record("\(state): the arc is Core Animation's, nothing else moves, got \(e.frameDemand)")
            return
        }
        e.ringLoopsOutside = false
        #expect(e.frameDemand == .display, "handed back, the ring is the canvas's to turn again")
    }

    @Test func onlyAPlainRotationIsHandedOver() {
        #expect(StateCueRenderer.loop(for: .working) == .spin)
        #expect(StateCueRenderer.loop(for: .thinking) == .orbit)
        for state in BotState.allCases where state != .working && state != .thinking {
            #expect(StateCueRenderer.loop(for: state) == nil, "\(state): a sweep, a pulse or a still ring stays on the canvas")
            let e = hosted(.luna, state: state)
            #expect(e.ringLoop(size: CGSize(width: Self.compact, height: Self.compact), at: CACurrentMediaTime()) == nil, "\(state)")
        }
    }

    @Test func theCanvasLeavesOutTheRingItHandedOver() throws {
        let e = hosted(.luna, state: .working)
        let without = try #require(BuddyRendering.image(of: e, size: 120))
        e.ringLoopsOutside = false
        let with = try #require(BuddyRendering.image(of: e, size: 120))
        #expect(BuddyRendering.coverage(with, alpha: 20) > BuddyRendering.coverage(without, alpha: 20) + 0.01)

        // A ring that is not a rotation is still the canvas's.
        let solid = hosted(.luna, state: .finished)
        let hostedSolid = try #require(BuddyRendering.image(of: solid, size: 120))
        solid.ringLoopsOutside = false
        let paintedSolid = try #require(BuddyRendering.image(of: solid, size: 120))
        #expect(abs(BuddyRendering.coverage(hostedSolid, alpha: 20) - BuddyRendering.coverage(paintedSolid, alpha: 20)) < 0.002)
    }

    @Test func theLoopCarriesTheStatesColourAndTheBuddysOutline() throws {
        let e = hosted(.luna, state: .working)
        let size = CGSize(width: Self.compact, height: Self.compact)
        let loop = try #require(e.ringLoop(size: size, at: CACurrentMediaTime()))
        #expect(loop.kind == .spin)
        #expect(loop.color == RGB(BotStates[.working]!.color))
        #expect(loop.opacity == 1)
        #expect(!loop.silhouette.isEmpty)
        #expect(abs(loop.center.x - size.width / 2) < 0.5)
        e.cue = .pip
        #expect(e.ringLoop(size: size, at: CACurrentMediaTime()) == nil, "no ring, nothing to turn")
    }

    /// Asking for the loop and then drawing happens every tick; a painter's
    /// eased values must not move twice for it.
    @Test func askingTwiceInOneFrameDoesNotEaseTwice() {
        let mem = BuddyMemory()
        mem.beginDraw(at: 10)
        #expect(mem.eased("ear", 1) == 1)
        mem.beginDraw(at: 10 + 1.0 / 60)
        let once = mem.eased("ear", 0, rate: 0.25)
        #expect(abs(once - 0.75) < 1e-6)
        mem.beginDraw(at: 10 + 1.0 / 60)
        #expect(mem.eased("ear", 0, rate: 0.25) == once, "the same frame, asked again")
        #expect(mem.isSettling)
    }

    /// Easing used to move by `rate` per draw, so twice as fast on a 120 Hz
    /// display and not at all between slow frames. It follows the clock now,
    /// and is exactly the old step at 60 frames a second.
    @Test func easingFollowsTheClockNotTheFrameCount() {
        func settle(over seconds: Double, fps: Double) -> CGFloat {
            let mem = BuddyMemory()
            mem.beginDraw(at: 0)
            _ = mem.eased("ear", 1)
            var v: CGFloat = 1
            for i in 1...Int(seconds * fps) {
                mem.beginDraw(at: Double(i) / fps)
                v = mem.eased("ear", 0, rate: 0.25)
            }
            return v
        }
        let at60 = settle(over: 0.2, fps: 60)
        #expect(abs(at60 - pow(0.75, 12)) < 1e-6, "sixty a second is the per-frame step it always was")

        // From the frame after the target changed, as far in the same time at any rate.
        func travel(fps: Double) -> CGFloat {
            let mem = BuddyMemory()
            mem.beginDraw(at: 0)
            _ = mem.eased("ear", 1)
            mem.beginDraw(at: 1 / fps)
            let first = mem.eased("ear", 0, rate: 0.25)
            var v = first
            for i in 1...Int(0.2 * fps) {
                mem.beginDraw(at: (1 + Double(i)) / fps)
                v = mem.eased("ear", 0, rate: 0.25)
            }
            return v / first
        }
        #expect(abs(travel(fps: 60) - pow(0.75, 12)) < 1e-6)
        #expect(abs(travel(fps: 120) - pow(0.75, 12)) < 1e-6, "as far in the same time at 120 a second")
        #expect(abs(travel(fps: 20) - pow(0.75, 12)) < 1e-6, "and on a slow beat")
    }

    /// On a slow beat the frame that first sees a new target is a tenth of a
    /// second after the last: six steps at once, and Kai's wig was 39 % of
    /// the way before it had been seen to move.
    @Test func aTargetThatChangesTakesOneStepNotALeap() {
        let mem = BuddyMemory()
        mem.beginDraw(at: 0)
        _ = mem.eased("wig", 0, rate: 0.08)
        mem.beginDraw(at: 0.1)
        _ = mem.eased("wig", 0, rate: 0.08)
        mem.beginDraw(at: 0.2)
        #expect(abs(mem.eased("wig", 1, rate: 0.08) - 0.08) < 1e-6)
    }

    /// The canvas can change size with the engine at rest — the island
    /// opening — and no step comes to tell the ring's layer. Its own layout
    /// does.
    @Test func theRingsLayerSaysWhenItsSizeChanges() {
        let view = RingLoopLayerView(frame: NSRect(x: 0, y: 0, width: 34, height: 74))
        var resized = 0
        view.onResize = { resized += 1 }
        view.layout()
        #expect(resized == 1)
        view.layout()
        #expect(resized == 1, "the same size is not news")
        view.setFrameSize(NSSize(width: 80, height: 120))
        view.layout()
        #expect(resized == 2)
    }

    // MARK: The pattern

    @Test func thePatternAndItsSpeedAreTheCanvass() {
        // spin: one arc 0.28 of a turn long on a faint track, 0.55 turns a second
        #expect(StateCueRenderer.turnsPerSecond(.spin) == 0.55)
        #expect(StateCueRenderer.pattern(.spin).map(\.location) == [0, 0.28, 0.28, 1])
        #expect(StateCueRenderer.pattern(.spin).map(\.alpha) == [1, 1, 0.22, 0.22])
        // orbit: two arcs 0.12 long, opposite each other, 0.16 turns a second
        #expect(StateCueRenderer.turnsPerSecond(.orbit) == 0.16)
        #expect(StateCueRenderer.pattern(.orbit).map(\.location) == [0, 0.12, 0.12, 0.5, 0.5, 0.62, 0.62, 1])
        #expect(StateCueRenderer.pattern(.orbit).map(\.alpha) == [1, 1, 0.22, 0.22, 1, 1, 0.22, 0.22])
    }

    // MARK: The layer

    @Test func coreAnimationTurnsTheArcAtTheCanvassSpeed() throws {
        let e = hosted(.luna, state: .working)
        let view = RingLoopLayerView(frame: NSRect(x: 0, y: 0, width: Self.compact, height: Self.compact + 40))
        #expect(view.isFlipped, "the canvas's coordinates: y down, turning clockwise")
        let now = CACurrentMediaTime()
        view.show(e.ringLoop(size: view.bounds.size, at: now), at: now, since: e.t0)
        let spin = try #require(view.turning?.animation(forKey: RingLoopLayerView.turnKey) as? CABasicAnimation)
        #expect(spin.keyPath == "transform.rotation.z")
        #expect(abs(spin.duration - 1 / 0.55) < 1e-9 && spin.repeatCount == .infinity)
        #expect((spin.toValue as? Double) == 2 * Double.pi)
        #expect(view.turning?.type == .conic)
        #expect(view.turning?.locations?.map(\.doubleValue) == [0, 0.28, 0.28, 1])

        e.setState(.thinking)
        view.show(e.ringLoop(size: view.bounds.size, at: now), at: now, since: e.t0)
        let orbit = try #require(view.turning?.animation(forKey: RingLoopLayerView.turnKey) as? CABasicAnimation)
        #expect(abs(orbit.duration - 1 / 0.16) < 1e-9)

        view.show(nil, at: now, since: e.t0)
        #expect(view.turning == nil, "no loop, no layer left turning")
    }

    /// The mask Core Animation shows the arc through is drawn with Core
    /// Graphics; the band the canvas paints is drawn by SwiftUI. Same band.
    @Test(arguments: [BuddyID.luna, .wisp, .sol, .miso])
    func theMaskIsTheBandTheCanvasPaints(_ id: BuddyID) throws {
        let side: CGFloat = 80, scale: CGFloat = 2
        let e = hosted(id, state: .working, size: side)
        let size = CGSize(width: side, height: side)
        let loop = try #require(e.ringLoop(size: size, at: CACurrentMediaTime()))

        // Core Graphics, y down like the canvas.
        let w = Int(side * scale), h = Int(side * scale)
        var cg = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(data: &cg, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        RingLoopLayerView.drawBand(loop, in: ctx)

        // SwiftUI, as `drawRing` paints it.
        let canvas = Canvas { c, _ in
            var c = c
            c.translateBy(x: loop.center.x, y: loop.center.y)
            if loop.tilt != 0 { c.rotate(by: .radians(loop.tilt)) }
            c.scaleBy(x: loop.scale.width, y: loop.scale.height)
            StateCueRenderer.fillBand(c, around: loop.silhouette, gap: loop.gap, width: loop.width, with: .color(.white))
        }.frame(width: side, height: side)
        let renderer = ImageRenderer(content: canvas.lunaEnvironment())
        renderer.scale = scale
        let painted = BuddyRendering.pixels(try #require(renderer.cgImage)).bytes

        var band = 0, off = 0, worst = 0
        for i in stride(from: 3, to: painted.count, by: 4) {
            let d = abs(Int(painted[i]) - Int(cg[i]))
            if painted[i] > 32 { band += 1 }
            if d > 40 { off += 1 }
            worst = max(worst, d)
        }
        #expect(band > 200, "\(id): the canvas paints a band")
        #expect(worst < 128, "\(id): a pixel differs by \(worst) of 255")
        #expect(Double(off) < Double(band) * 0.08, "\(id): \(off) of \(band) band pixels differ")
    }
}
