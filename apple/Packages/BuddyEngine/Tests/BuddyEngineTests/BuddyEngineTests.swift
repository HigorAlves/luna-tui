import CoreGraphics
import Testing
@testable import BuddyEngine

@Suite struct EaseTests {
    @Test func everyCurveRunsFromZeroToOne() {
        let curves: [(CGFloat) -> CGFloat] = [Ease.out, Ease.easeIn, Ease.inOut, Ease.lin, Ease.back]
        for curve in curves {
            #expect(abs(curve(0)) < 1e-9)
            #expect(abs(curve(1) - 1) < 1e-9)
        }
    }

    @Test func outLeadsAndInLags() {
        #expect(Ease.out(0.5) > 0.5)
        #expect(Ease.easeIn(0.5) < 0.5)
        #expect(abs(Ease.inOut(0.5) - 0.5) < 1e-9)
        #expect(Ease.lin(0.3) == 0.3)
    }

    @Test func backOvershootsPastOneBeforeSettling() {
        #expect((0..<100).map { Ease.back(CGFloat($0) / 100) }.max()! > 1)
        #expect(Ease.backOvershoot(0.8, Ease.Overshoot.greeting) > Ease.backOvershoot(0.8, Ease.Overshoot.body))
    }

    @Test func clampLerpAndSegment() {
        #expect(Ease.clamp(5, 0, 1) == 1)
        #expect(Ease.clamp(-5, 0, 1) == 0)
        #expect(Ease.lerp(10, 20, 0.5) == 15)
        #expect(Ease.seg(5, 0, 10) == 0.5)
        #expect(Ease.seg(-1, 0, 10) == 0)
        #expect(Ease.seg(11, 0, 10) == 1)
    }
}

@Suite struct FrameDemandTests {
    @Test func aFastDriftIsEveryFrame() {
        #expect(FrameDemand.drifting(at: 60) == .display)
        #expect(FrameDemand.drifting(at: 31) == .display)
    }

    @Test func aSlowDriftIsABeatOfItsRate() {
        #expect(FrameDemand.drifting(at: 20) == .ambient(interval: 1.0 / 20))
        #expect(FrameDemand.drifting(at: 30) == .ambient(interval: 1.0 / 30))
    }

    @Test func aDriftBelowTheFloorRunsAtTheSlowestBeat() {
        #expect(FrameDemand.drifting(at: 2) == .ambient(interval: 1.0 / 10))
        #expect(FrameDemand.drifting(at: 0) == .ambient(interval: 1.0 / 10))
    }
}

@Suite struct BuddyShapeTests {
    @Test func aSuperellipseIsClosedAndWithinItsHalfExtents() {
        let points = BuddyShape.superellipse(halfWidth: 20, halfHeight: 10, degree: 2.7, segments: 64)
        #expect(points.count == 65)
        #expect(abs(points.first!.x - points.last!.x) < 1e-6 && abs(points.first!.y - points.last!.y) < 1e-6)
        #expect(points.allSatisfy { abs($0.x) <= 20 + 1e-6 && abs($0.y) <= 10 + 1e-6 })
        #expect(abs(points.map(\.x).max()! - 20) < 1e-6)
    }

    @Test func degreeTwoIsAnEllipse() {
        for p in BuddyShape.superellipse(halfWidth: 20, halfHeight: 10, degree: 2, segments: 32) {
            #expect(abs(pow(p.x / 20, 2) + pow(p.y / 10, 2) - 1) < 1e-6)
        }
    }

    @Test func aHigherDegreeIsBoxier() {
        func area(_ n: CGFloat) -> CGFloat {
            let p = BuddyShape.superellipse(halfWidth: 10, halfHeight: 10, degree: n, segments: 128)
            var sum: CGFloat = 0
            for i in 0..<(p.count - 1) { sum += p[i].x * p[i + 1].y - p[i + 1].x * p[i].y }
            return abs(sum) / 2
        }
        #expect(area(3.2) > area(2.7))
        #expect(area(2.7) > area(2))
    }

    @Test func aRoundStarHasItsPointUpAndItsRadiiBetweenInnerAndOuter() {
        let points = BuddyShape.roundStar(outerRadius: 10, innerRadius: 6, points: 5, pointiness: 1, segments: 100)
        let top = points[0]
        #expect(abs(top.x) < 1e-6 && abs(top.y + 10) < 1e-6)
        let radii = points.map { hypot($0.x, $0.y) }
        #expect(radii.min()! >= 6 - 1e-6 && radii.max()! <= 10 + 1e-6)
    }

    @Test func noMorphIsTheBlobAndFullMorphIsTheMailbox() {
        func body(_ morph: CGFloat) -> [CGPoint] {
            BuddyShape.body(halfWidth: 10, halfHeight: 10, degree: 2.7, segments: 32, morph: morph,
                            mailboxHalfWidth: 12, mailboxHalfHeight: 8, mailboxCornerRadius: 3)
        }
        #expect(body(0) == BuddyShape.superellipse(halfWidth: 10, halfHeight: 10, degree: 2.7, segments: 32))
        let boxed = body(1)
        #expect(boxed.allSatisfy { abs($0.x) <= 12 + 1e-6 && abs($0.y) <= 8 + 1e-6 })
        #expect(abs(boxed[0].x - 12) < 1e-6)
    }

    @Test func aRayLeavesARoundedRectOnItsSideOrItsCorner() {
        let side = BuddyShape.rayRoundedRect(ca: 1, sa: 0, halfWidth: 10, halfHeight: 5, cornerRadius: 2)
        #expect(abs(side.x - 10) < 1e-6 && abs(side.y) < 1e-6)
        let d = 1 / CGFloat(2).squareRoot()
        let corner = BuddyShape.rayRoundedRect(ca: d, sa: d, halfWidth: 10, halfHeight: 10, cornerRadius: 4)
        // The corner arc is inside the sharp corner and at the arc's radius from its centre.
        #expect(hypot(corner.x - 6, corner.y - 6) - 4 < 1e-6 && hypot(corner.x, corner.y) < 10 * CGFloat(2).squareRoot())
    }
}
