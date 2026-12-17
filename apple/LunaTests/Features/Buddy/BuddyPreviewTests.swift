import Testing
import SwiftUI
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The buddy drawn outside the island (the Agents window's headers, the
/// board's, Settings' picker) ran a display-rate timeline: a frame every
/// refresh for a buddy standing still, for as long as the window was open,
/// at the same ~2.5 ms a frame the island pays. It takes the island's clock
/// now: the engine says how often its picture changes, and the preview
/// asks for no more.
@MainActor
struct BuddyPreviewTests {

    /// A still buddy, as `FrameDemandTests.quiet` makes one.
    private func quiet(_ id: BuddyID = .luna) -> BotEngine {
        let e = BuddyRendering.engine(id)
        e.nextBlink = CACurrentMediaTime() + 600
        e.tweens.removeAll(); e.locks.removeAll(); e.particles.removeAll()
        e.cancelAllActions()
        e.eyeOverride = nil
        e.lastAmbient = CACurrentMediaTime() + 600
        for i in 0..<240 {
            e.update(dt: 1.0 / 60)
            if i == 0 || i == 120 || i == 238 { _ = BuddyRendering.image(of: e, size: 40) }
        }
        e.update(dt: 1.0 / 60)
        return e
    }

    @Test func thePreviewDrawsOnTheEnginesClock() throws {
        let source = try String(contentsOfFile: LunaSources.path("BuddyPreviewView.swift"), encoding: .utf8)
        #expect(!source.contains("TimelineView(.animation)"), "a frame every refresh, whatever is in it")
        #expect(source.contains("TimelineView(BuddyFrameSchedule(demand: frames.demand"))
    }

    /// The frames holder follows an engine of its own, as the controller's does.
    @Test func framesFollowTheEngineTheyAreGiven() {
        let e = quiet()
        let frames = BuddyFrames(following: e)
        #expect(frames.demand == e.frameDemand)
        e.wake()
        #expect(frames.demand == .display)
    }

    /// The gaze wandered on a sine of the clock: every frame a new picture,
    /// so the preview could never rest. It glances now: a new direction
    /// every few seconds, eased by the engine, nothing between.
    @Test func aGlanceIsAFewSecondsApartAndInsideTheEyesRange() {
        for u in [(0.0, 0.0, 0.0), (1.0, 1.0, 1.0), (0.5, 0.25, 0.75)] {
            let g = BuddyPreviewView.glance(u.0, u.1, u.2)
            #expect(abs(g.x) <= 0.55 && abs(g.y) <= 0.25, "\(u)")
            #expect(g.wait >= 2 && g.wait <= 5, "\(u)")
        }
        #expect(BuddyPreviewView.glance(0, 0, 0).x == -0.55 && BuddyPreviewView.glance(1, 1, 1).x == 0.55)
        #expect(BuddyPreviewView.glance(0, 0, 0).wait == 2 && BuddyPreviewView.glance(1, 1, 1).wait == 5)
    }

    @Test func aPreviewWithAGlancePendingRestsUntilIt() {
        let e = quiet()
        let before = CACurrentMediaTime()
        BuddyPreviewView.scheduleGlance(on: e)
        e.update(dt: 1.0 / 60); e.update(dt: 1.0 / 60); e.update(dt: 1.0 / 60)
        guard case .rest(let until) = e.frameDemand else {
            Issue.record("a still buddy with a glance to come rests, got \(e.frameDemand)")
            return
        }
        #expect(until >= before + 2 && until <= before + 5.1, "until the glance is due")
    }

    private var repoRoot: String {
        LunaSources.appRoot.path
    }
}
