import Testing
import SwiftUI
import Foundation
import CoreGraphics
import LunaDesign
@testable import BuddyEngine

/// `BuddyShape` is the single implementation of the body geometry, for both
/// silhouettes: Luna's superellipse disc and Starfy's rounded star. The degrees
/// that used to live in `BuddyShape.Degree` now come from `BuddySkin`,
/// since they describe a buddy rather than the primitive.
struct AppBuddyShapeTests {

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
struct AppEaseTests {

    @Test func plainBackUsesTheBodyOvershoot() {
        for t in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(Ease.back(CGFloat(t)) == Ease.backOvershoot(CGFloat(t), Ease.Overshoot.body))
        }
    }

}
