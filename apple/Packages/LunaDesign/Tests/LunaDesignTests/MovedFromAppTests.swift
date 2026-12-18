import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import LunaDesign

// Tests of LunaDesign's own types that lived in the app's test target.

extension RGBTests {
    @Test func luminanceRunsFromBlackToWhite() {
        #expect(RGB(hex: "#FFFFFF").luminance > 0.99 && RGB.black.luminance < 0.01)
    }
}

extension MotionTests {
    @Test func anArrivalWaitsOutTheLeaveExactly() {
        #expect(Motion.contentIn(false) == Motion.contentIn(false, waits: false).delay(Motion.contentLeave(false)))
    }

    @Test func everyTokenHasAValueOfItsOwnWithMotionOn() {
        let tokens: [(String, (Bool) -> Animation)] = [
            ("open", Motion.open), ("close", Motion.close),
            ("contentOut", Motion.contentOut), ("contentIn", { Motion.contentIn($0) }),
            ("contentIn, back", { Motion.contentIn($0, waits: false) }),
            ("select", Motion.select), ("pop", Motion.pop), ("fade", Motion.fade),
            ("press", Motion.press), ("tick", Motion.tick), ("follow", Motion.follow),
        ]
        for (name, token) in tokens {
            #expect(token(false) != Motion.reduced, "\(name) has a value of its own without Reduce Motion")
        }
    }
}

@Suite struct IslandStyleMeterTests {
    @Test func theMeterScale() {
        let rows: [(Int, String)] = [(0, StateInk.finished), (59, StateInk.finished), (60, StateInk.approval),
                                     (84, StateInk.approval), (85, StateInk.error), (100, StateInk.error)]
        for (percent, hex) in rows { #expect(IslandStyle.meterHex(percent) == hex, "\(percent) %") }
    }
}

@MainActor @Suite struct LoopLayerTests {
    private func loopView(_ loop: LoopLayer.Loop, still: Bool, size: CGSize = CGSize(width: 14, height: 14)) -> LoopLayerView {
        let view = LoopLayerView(frame: NSRect(origin: .zero, size: size))
        view.holdsStill = still
        view.loop = loop
        view.layout()
        return view
    }

    /// The study stops its spinner and its pulse under `prefers-reduced-motion`. The spinner's arc
    /// stays, at rest on its track; the pulse's ring is not there at all.
    @Test func reduceMotionHoldsTheLoopsStill() throws {
        let spin = loopView(.spin(.systemBlue), still: true)
        let arc = try #require(spin.moving)
        #expect(arc.animation(forKey: LoopLayerView.loopKey) == nil)
        #expect(arc.opacity == 1 && spin.layer?.sublayers?.count == 2, "the track and the arc are still drawn")

        let pulse = loopView(.pulse(.systemOrange), still: true)
        let ring = try #require(pulse.moving)
        #expect(ring.animation(forKey: LoopLayerView.loopKey) == nil)
        #expect(ring.opacity == 0)

        let dots = loopView(.dots(.white), still: true, size: CGSize(width: 27, height: 13))
        #expect(dots.movers.count == 3)
        #expect(dots.movers.allSatisfy { $0.animation(forKey: LoopLayerView.loopKey) == nil })
    }

    @Test func turningReduceMotionOnStopsALoopThatIsRunning() {
        let view = loopView(.spin(.systemBlue), still: false)
        #expect(view.moving?.animation(forKey: LoopLayerView.loopKey) != nil)
        view.holdsStill = true
        #expect(view.moving?.animation(forKey: LoopLayerView.loopKey) == nil)
        view.holdsStill = false
        #expect(view.moving?.animation(forKey: LoopLayerView.loopKey) != nil)
    }

    /// Core Animation runs the typing dots: 0.6 to 1.2 and back over 0.45 s each way, each dot 0.14 s after the one before.
    @Test func theTypingDotsRunInCoreAnimation() throws {
        let view = loopView(.dots(.white), still: false, size: CGSize(width: 27, height: 13))
        #expect(view.movers.count == 3)
        let swells = try view.movers.map { try #require($0.animation(forKey: LoopLayerView.loopKey) as? CABasicAnimation) }
        for swell in swells {
            #expect(swell.keyPath == "transform.scale" && swell.duration == 0.45)
            #expect(swell.autoreverses && swell.repeatCount == .infinity)
            #expect((swell.fromValue as? CGFloat) == 0.6 && (swell.toValue as? CGFloat) == 1.2)
        }
        #expect(abs((swells[1].beginTime - swells[0].beginTime) - 0.14) < 0.0001)
        #expect(abs((swells[2].beginTime - swells[1].beginTime) - 0.14) < 0.0001)
        #expect(view.movers.map(\.position) == [CGPoint(x: 4.5, y: 6.5), CGPoint(x: 13.5, y: 6.5), CGPoint(x: 22.5, y: 6.5)])
        #expect(view.movers.allSatisfy { $0.bounds.size == CGSize(width: 5, height: 5) })
    }

    /// The dash moves 20 points a second (one 6 + 5 pattern in 0.55 s) and a resting border breathes between 11 % and 15 % white.
    @Test func theDropZonesBorderMarchesInCoreAnimation() throws {
        let size = CGSize(width: 300, height: 120)
        let resting = loopView(.march(.white, breathes: true), still: false, size: size)
        let border = try #require(resting.moving)
        #expect(border.lineDashPattern == [6, 5] && border.lineWidth == 1.5)
        let loop = try #require(border.animation(forKey: LoopLayerView.loopKey) as? CAAnimationGroup)
        let parts = try #require(loop.animations as? [CABasicAnimation])
        let march = try #require(parts.first { $0.keyPath == "lineDashPhase" })
        #expect((march.toValue as? CGFloat) == 11 && march.duration == 0.55 && march.repeatCount == .infinity)
        let breath = try #require(parts.first { $0.keyPath == "opacity" })
        #expect((breath.fromValue as? Float) == 0.11 && (breath.toValue as? Float) == 0.15 && breath.autoreverses)

        let over = loopView(.march(.systemGreen, breathes: false), still: false, size: size)
        let overLoop = try #require(over.moving?.animation(forKey: LoopLayerView.loopKey) as? CAAnimationGroup)
        #expect(overLoop.animations?.count == 1, "under a file it marches without breathing")
        #expect(over.moving?.opacity == 0.65)

        let still = loopView(.march(.white, breathes: true), still: true, size: size)
        #expect(still.moving?.animation(forKey: LoopLayerView.loopKey) == nil)
        #expect(still.moving?.opacity == 0.13)
    }

    @Test func aSpinAndAPulseRunInCoreAnimation() throws {
        let view = LoopLayerView(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        view.loop = .spin(.systemBlue)
        view.layout()
        let spin = try #require(view.moving?.animation(forKey: LoopLayerView.loopKey) as? CABasicAnimation)
        #expect(spin.keyPath == "transform.rotation.z" && spin.duration == 0.9 && spin.repeatCount == .infinity)
        #expect((spin.toValue as? Double) == 2 * Double.pi, "clockwise in a flipped view, as the shape turned")
        #expect(view.isFlipped)

        view.loop = .pulse(.systemOrange)
        let pulse = try #require(view.moving?.animation(forKey: LoopLayerView.loopKey) as? CAAnimationGroup)
        #expect(pulse.duration == 1.6 && pulse.repeatCount == .infinity)
        #expect(pulse.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath }.sorted() == ["opacity", "transform.scale"])
    }
}

@Suite struct NotchComponentsTests {
    @Test func aClockTakesTheBoardsTones() {
        #expect(NotchClockPill.hex(.plain) == nil)
        #expect(NotchClockPill.hex(.warn) == StateInk.approval)
        #expect(NotchClockPill.hex(.over) == StateInk.error)
    }

    /// A key with no symbol ("space") stays a word.
    @Test func aButtonsKeyIsDrawnAsItsSymbol() {
        #expect(NotchButton.symbol(forKey: "↩") == "return")
        #expect(NotchButton.symbol(forKey: "⌫") == "delete.left")
        #expect(NotchButton.symbol(forKey: "⇥") == "arrow.right.to.line")
        #expect(NotchButton.symbol(forKey: "space") == nil)
    }

    @Test func thePagerCountsFromOne() {
        #expect(NotchQueuePager.words(index: 0, count: 4) == "1 of 4")
        #expect(NotchQueuePager.words(index: 3, count: 4) == "4 of 4")
        #expect(NotchQueuePager.words(index: 9, count: 4) == "4 of 4", "never past the last")
    }

    @Test func theStoriesBarLightsTheCurrentAndGreensTheAnswered() {
        let amber = NotchStoriesBar.Segment(hex: StateInk.approval)
        #expect(NotchStoriesBar.look(amber, isCurrent: true) == (14, StateInk.approval, 1))
        #expect(NotchStoriesBar.look(amber, isCurrent: false) == (6, StateInk.approval, 0.3))
        #expect(NotchStoriesBar.look(.init(answered: true), isCurrent: false).hex == StateInk.finished)
    }

    @Test func theMiniTimelinePlacesBlocksOnTheDay() {
        let from = Date(timeIntervalSince1970: 0), to = from.addingTimeInterval(9 * 3600)
        let block = NotchMiniTimeline.Block(id: "a", kind: .task, start: from.addingTimeInterval(3600), end: from.addingTimeInterval(2 * 3600))
        let e = NotchMiniTimeline.extent(block, from: from, to: to)
        #expect(abs((e?.x ?? 0) - 1.0 / 9) < 0.0001 && abs((e?.width ?? 0) - 1.0 / 9) < 0.0001)
        let before = NotchMiniTimeline.Block(id: "b", kind: .suggestion, start: from.addingTimeInterval(-7200), end: from.addingTimeInterval(-3600))
        #expect(NotchMiniTimeline.extent(before, from: from, to: to) == nil)
        #expect(NotchMiniTimeline.fraction(to.addingTimeInterval(60), from: from, to: to) == 1, "clamped to the strip")
    }

    /// The window's chip keeps a faint tile at rest only on the island's black.
    @MainActor @Test func aChipRestsOnATileOnlyOnBlack() {
        #expect(ComposerChip<EmptyView>.fill(open: false, hovered: false) == .clear)
        #expect(ComposerChip<EmptyView>.fill(open: false, hovered: false, restsOnTile: true) != .clear)
    }
}
