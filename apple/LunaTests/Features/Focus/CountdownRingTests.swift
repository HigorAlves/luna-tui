import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The ring is drawn in Canvas, so the sweep is kept as pure geometry that can
/// be checked without rendering — the same split `BuddyShape` and `IslandShape`
/// already use.
@Suite
struct CountdownRingTests {

    private func close(_ a: Double, _ b: Double, _ tol: Double = 0.0001) -> Bool {
        abs(a - b) < tol
    }

    // MARK: - Sweep

    @Test func theArcStartsAtTwelveOClock() {
        #expect(close(RingGeometry.startAngle.degrees, -90))
    }

    @Test func theSweepRunsClockwiseFromNoneToFull() {
        #expect(close(RingGeometry.endAngle(progress: 0).degrees, -90))
        #expect(close(RingGeometry.endAngle(progress: 0.25).degrees, 0))
        #expect(close(RingGeometry.endAngle(progress: 0.5).degrees, 90))
        #expect(close(RingGeometry.endAngle(progress: 1).degrees, 270))
    }

    @Test func progressIsClampedSoAnOverrunCannotWrapTheArc() {
        #expect(close(RingGeometry.endAngle(progress: 1.8).degrees, 270))
        #expect(close(RingGeometry.endAngle(progress: -3).degrees, -90))
    }

    // MARK: - The head dot

    @Test func theHeadDotRidesTheArc() {
        let c = CGPoint(x: 50, y: 50)
        let r: CGFloat = 20

        let top = RingGeometry.head(progress: 0, center: c, radius: r)
        #expect(close(Double(top.x), 50))
        #expect(close(Double(top.y), 30), "progress 0 sits at the top of the circle")

        let right = RingGeometry.head(progress: 0.25, center: c, radius: r)
        #expect(close(Double(right.x), 70))
        #expect(close(Double(right.y), 50))

        let bottom = RingGeometry.head(progress: 0.5, center: c, radius: r)
        #expect(close(Double(bottom.x), 50))
        #expect(close(Double(bottom.y), 70))

        let left = RingGeometry.head(progress: 0.75, center: c, radius: r)
        #expect(close(Double(left.x), 30))
        #expect(close(Double(left.y), 50))
    }

    @Test func afullSweepReturnsToTheStart() {
        let c = CGPoint(x: 0, y: 0)
        let start = RingGeometry.head(progress: 0, center: c, radius: 10)
        let end   = RingGeometry.head(progress: 1, center: c, radius: 10)
        #expect(close(Double(start.x), Double(end.x)))
        #expect(close(Double(start.y), Double(end.y)))
    }

    // MARK: - Phase identity

    @Test func eachPhaseHasItsOwnAccentSoTheRingReadsAtAGlance() {
        let hexes = PomodoroPhase.allCases.map(\.accentHex)
        #expect(Set(hexes).count == PomodoroPhase.allCases.count,
                "no two phases may share a colour")
    }

    @Test func focusAndBreakAreNotTheSameHue() {
        #expect(PomodoroPhase.focus.accentHex != PomodoroPhase.shortBreak.accentHex)
        #expect(PomodoroPhase.shortBreak.accentHex != PomodoroPhase.longBreak.accentHex)
    }

}
