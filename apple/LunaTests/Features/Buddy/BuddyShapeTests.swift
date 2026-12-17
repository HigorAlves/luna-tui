import Testing
import SwiftUI
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `BuddyShape` is the single implementation of the body geometry, for both
/// silhouettes: Luna's superellipse disc and Starfy's rounded star. The degrees
/// that used to live in `BuddyShape.Degree` now come from `BuddySkin`,
/// since they describe a buddy rather than the primitive.
struct BuddyShapeTests {

    @Test func superellipseTouchesItsHalfExtentsOnTheAxes() {
        let pts = BuddyShape.superellipse(halfWidth: 114, halfHeight: 88,
                                          degree: BuddySkin.luna.degree, segments: 72)
        #expect(pts.count == 73, "one point per segment plus the closing repeat")
        #expect(abs(pts[0].x - 114) < 1e-9)
        #expect(abs(pts[0].y) < 1e-9)
        #expect(abs(pts[18].x) < 1e-9)
        #expect(abs(pts[18].y - 88) < 1e-9)
    }

    @Test func firstAndLastPointCoincideSoThePolygonCloses() {
        let pts = BuddyShape.superellipse(halfWidth: 40, halfHeight: 30,
                                          degree: 3.2, segments: 96)
        #expect(pts.count == 97)
        #expect(hypot(pts[0].x - pts[96].x, pts[0].y - pts[96].y) < 1e-6)
    }

    /// A higher degree is boxier.
    @Test func higherDegreeIsBoxier() {
        let round = BuddyShape.superellipse(halfWidth: 100, halfHeight: 100,
                                            degree: BuddySkin.luna.degree, segments: 72)
        let boxy  = BuddyShape.superellipse(halfWidth: 100, halfHeight: 100,
                                            degree: 3.2, segments: 72)
        let diagonal = 9   // a = pi/4
        #expect(boxy[diagonal].x > round[diagonal].x,
                "a higher degree must bulge further at 45 degrees")
    }

    /// Luna is a moon, so her disc sits near a true ellipse (degree 2) rather
    /// than at the original squircle's 2.7. Pinning it stops a silent drift back.
    @Test func lunaIsNearlyRound() {
        #expect(BuddySkin.luna.degree == 2.1)
        #expect(BuddySkin.luna.halfWidth == 1.06)
        #expect(BuddySkin.luna.halfHeight == 0.96)
        // Slightly wider than tall: squash-and-stretch needs an aspect ratio to
        // read against, which a perfect circle does not give it.
        #expect(BuddySkin.luna.halfWidth > BuddySkin.luna.halfHeight)
    }

    @Test func degreeTwoIsExactlyAnEllipse() {
        let pts = BuddyShape.superellipse(halfWidth: 50, halfHeight: 30,
                                          degree: 2, segments: 72)
        for p in pts {
            #expect(abs(pow(p.x / 50, 2) + pow(p.y / 30, 2) - 1) < 1e-9)
        }
    }

    @Test func rayRoundedRectStillHitsEdgesAndCorners() {
        let right = BuddyShape.rayRoundedRect(ca: 1, sa: 0, halfWidth: 100, halfHeight: 94, cornerRadius: 42)
        #expect(abs(right.x - 100) < 1e-9)
        #expect(abs(right.y) < 1e-9)

        let a = CGFloat.pi / 4
        let corner = BuddyShape.rayRoundedRect(ca: cos(a), sa: sin(a),
                                               halfWidth: 100, halfHeight: 94, cornerRadius: 42)
        let centre = CGPoint(x: 100 - 42, y: 94 - 42)
        #expect(abs(hypot(corner.x - centre.x, corner.y - centre.y) - 42) < 1e-9)
    }
}

/// Starfy's silhouette. The load-bearing property is that the star keeps a
/// round core wide enough to sit two eyes on — a classic sharp star does not,
/// which is why this is a smooth radius function rather than fillet corners.
struct RoundStarTests {

    private func star(innerRadius ri: CGFloat = BuddySkin.starfy.innerRadius,
                      points: Int = BuddySkin.starfy.points,
                      pointiness: CGFloat = BuddySkin.starfy.pointiness) -> [CGPoint] {
        BuddyShape.roundStar(outerRadius: 100, innerRadius: 100 * ri,
                             points: points, pointiness: pointiness, segments: 720)
    }

    @Test func radiusStaysBetweenTheInnerAndOuterBounds() {
        let pts = star()
        let radii = pts.map { hypot($0.x, $0.y) }
        #expect(radii.min()! >= 62 - 1e-6)
        #expect(radii.max()! <= 100 + 1e-6)
        #expect(abs(radii.max()! - 100) < 1e-6, "the points must reach the outer radius")
        #expect(abs(radii.min()! - 62) < 1e-6, "the valleys must reach the inner radius")
    }

    @Test func hasOneLobePerPoint() {
        for n in [4, 5, 6] {
            let pts = star(points: n).dropLast()          // drop the closing repeat
            let radii = pts.map { hypot($0.x, $0.y) }
            var peaks = 0
            for i in radii.indices {
                let prev = radii[(i - 1 + radii.count) % radii.count]
                let next = radii[(i + 1) % radii.count]
                if radii[i] > prev && radii[i] >= next { peaks += 1 }
            }
            #expect(peaks == n, "\(n)-point star produced \(peaks) lobes")
        }
    }

    @Test func aPointSitsStraightUp() {
        let pts = star()
        #expect(abs(pts[0].x) < 1e-9)
        #expect(abs(pts[0].y + 100) < 1e-6, "t = 0 must be the top point, not a valley")
    }

    @Test func polygonCloses() {
        let pts = star()
        #expect(hypot(pts[0].x - pts.last!.x, pts[0].y - pts.last!.y) < 1e-6)
    }

    /// The core has to be wide enough for two eyes at Starfy's spacing and
    /// size, or the face falls off the shape. This is the constraint that set
    /// the 0.62 inner radius in the first place.
    @Test func coreIsWideEnoughForTheFace() {
        let skin = BuddySkin.starfy
        // Eye centres sit at sin(spacing) * halfWidth * eyeInset, in units of R.
        let eyeCentre = sin(skin.eyeSpacing) * skin.halfWidth * skin.eyeInset
        let eyeOuterEdge = eyeCentre + skin.eyeWidth * skin.eyeScale / 2
        // Worst case the eye row crosses a valley, so compare against the inner
        // radius rather than the outer.
        let core = skin.halfWidth * skin.innerRadius
        #expect(eyeOuterEdge < core,
                "eyes reach \(eyeOuterEdge)R but the core is only \(core)R wide")
    }

    @Test func higherPointinessMakesSharperPoints() {
        // Area shrinks as the lobes narrow toward true points.
        func area(_ pts: [CGPoint]) -> CGFloat {
            var a: CGFloat = 0
            for i in 0..<(pts.count - 1) { a += pts[i].x * pts[i+1].y - pts[i+1].x * pts[i].y }
            return abs(a) / 2
        }
        #expect(area(star(pointiness: 1.25)) < area(star(pointiness: 0.6)))
    }

    @Test func starfyMatchesTheApprovedPrototype() {
        #expect(BuddySkin.starfy.innerRadius == 0.62)
        #expect(BuddySkin.starfy.points == 5)
        #expect(BuddySkin.starfy.pointiness == 1.25)
    }
}

/// The easing curves were duplicated between `Ease` and the greeting's private
/// `GE`. They now share one home; these pin the one value that legitimately
/// differs between the two design references.
struct EaseTests {

    @Test func allCurvesRunFromZeroToOne() {
        for curve in [Ease.out, Ease.easeIn, Ease.inOut, Ease.lin, Ease.back] {
            #expect(abs(curve(0)) < 1e-12)
            #expect(abs(curve(1) - 1) < 1e-12)
        }
    }

    @Test func backOvershootsAndTheTwoReferencesDifferSlightly() {
        // Both overshoot past 1 before settling.
        #expect(Ease.backOvershoot(0.8, Ease.Overshoot.body) > 1)
        #expect(Ease.backOvershoot(0.8, Ease.Overshoot.greeting) > 1)

        #expect(Ease.Overshoot.body == 1.3)
        #expect(Ease.Overshoot.greeting == 1.70158)
        #expect(Ease.Overshoot.greeting != Ease.Overshoot.body,
                "kept distinct so neither animation changes")
    }

    @Test func plainBackUsesTheBodyOvershoot() {
        for t in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(Ease.back(CGFloat(t)) == Ease.backOvershoot(CGFloat(t), Ease.Overshoot.body))
        }
    }

    @Test func easeInIsSlowAtTheStartAndOutIsFast() {
        #expect(Ease.easeIn(0.25) < 0.25, "eases in")
        #expect(Ease.out(0.25) > 0.25, "eases out")
        #expect(Ease.lin(0.25) == 0.25)
    }
}
