import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Pins Luna's body geometry: the superellipse disc, the mailbox rounded rect,
/// and the continuous morph between them. These are the numbers that define the
/// buddy's silhouette, so any refactor must leave them untouched.
///
/// The sampling count and degree come from `BuddySkin.luna` rather than
/// being written out here, so the pins follow the buddy instead of going
/// stale the next time it is retuned.
@MainActor
struct GeometryTests {

    private let R: CGFloat  = 100
    private var rx: CGFloat { 100 * BuddySkin.luna.halfWidth }
    private var ry: CGFloat { 100 * BuddySkin.luna.halfHeight }
    private var segments: Int { BuddySkin.luna.segments }

    private func points(_ path: Path) -> [CGPoint] {
        var pts: [CGPoint] = []
        var closed = false
        path.forEach { element in
            switch element {
            case .move(let p):          pts.append(p)
            case .line(let p):          pts.append(p)
            case .closeSubpath:         closed = true
            case .curve(let p, _, _):   pts.append(p)
            case .quadCurve(let p, _):  pts.append(p)
            }
        }
        #expect(closed, "body path must be closed")
        return pts
    }

    /// Luna's disc morphing to the mailbox (1.0 R wide, 0.94 R tall, 0.42 R corners).
    private func body(morph: CGFloat) -> [CGPoint] {
        let samples = BuddyShape.body(halfWidth: rx, halfHeight: ry, degree: BuddySkin.luna.degree, segments: segments,
                                      morph: morph, mailboxHalfWidth: R, mailboxHalfHeight: 0.94 * R, mailboxCornerRadius: 0.42 * R)
        return points(Path { $0.addLines(samples); $0.closeSubpath() })
    }

    @Test func bodyIsAClosedLoopOfTheSkinsSegmentCount() {
        // i in 0...n: one move plus n lines, last point coincides with the first.
        let pts = body(morph: 0)
        #expect(pts.count == segments + 1)
        #expect(hypot(pts[0].x - pts[segments].x, pts[0].y - pts[segments].y) < 1e-6)
    }

    @Test func superellipseTouchesItsRadiiOnTheAxes() {
        let pts = body(morph: 0)
        // a = 0 → (rx, 0); a = pi/2 is a quarter of the way round → (0, ry)
        let quarter = segments / 4
        #expect(abs(pts[0].x - rx) < 1e-6)
        #expect(abs(pts[0].y) < 1e-6)
        #expect(abs(pts[quarter].x) < 1e-6)
        #expect(abs(pts[quarter].y - ry) < 1e-6)

        #expect(abs(pts.map { abs($0.x) }.max()! - rx) < 1e-6)
        #expect(abs(pts.map { abs($0.y) }.max()! - ry) < 1e-6)
    }

    /// Luna's degree (2.1) is only just above a true ellipse, so at 45° she
    /// bulges past rx/sqrt(2) — but barely. The original squircle's 2.7 bulged much further;
    /// this is the measurable difference between a squircle and a moon.
    @Test func superellipseIsOnlyJustFatterThanAnEllipse() {
        let pts = body(morph: 0)
        let at45 = pts[segments / 8]   // a = pi/4
        let ellipseX = rx / sqrt(2)
        #expect(at45.x > ellipseX)
        #expect(at45.y > ry / sqrt(2))
        // Well under the ~6% bulge that degree 2.7 produced.
        #expect((at45.x - ellipseX) / ellipseX < 0.03,
                "degree \(BuddySkin.luna.degree) should sit close to a true ellipse")
    }

    @Test func superellipseIsSymmetricAboutBothAxes() {
        let pts = body(morph: 0)
        for i in 1..<(segments / 4) {
            let q1 = pts[i], q2 = pts[segments / 2 - i]      // mirror in x
            #expect(abs(q1.x + q2.x) < 1e-6)
            #expect(abs(q1.y - q2.y) < 1e-6)
        }
    }

    /// At full morph the body is the mailbox: half-extents 1.00R x 0.94R.
    @Test func fullMorphMatchesTheMailboxRect() {
        let pts = body(morph: 1)
        #expect(abs(pts.map { abs($0.x) }.max()! - R * 1.00) < 1e-3)
        #expect(abs(pts.map { abs($0.y) }.max()! - R * 0.94) < 1e-3)
    }

    /// Every vertex travels continuously from superellipse to rect — no vertex
    /// jumps, which is what keeps the morph from popping.
    @Test func morphIsContinuousPerVertex() {
        var previous = body(morph: 0)
        for stepIndex in 1...100 {
            let current = body(morph: CGFloat(stepIndex) / 100)
            for i in previous.indices {
                let d = hypot(current[i].x - previous[i].x, current[i].y - previous[i].y)
                #expect(d < 1.0, "vertex \(i) jumped \(d)pt at morph \(stepIndex)/100")
            }
            previous = current
        }
    }

    @Test func rayRoundedRectHitsEdgesOnTheAxes() {
        let w: CGFloat = 100, h: CGFloat = 94, cr: CGFloat = 42

        let right = BuddyShape.rayRoundedRect(ca: 1, sa: 0, halfWidth: w, halfHeight: h, cornerRadius: cr)
        #expect(abs(right.x - w) < 1e-6)
        #expect(abs(right.y) < 1e-6)

        let up = BuddyShape.rayRoundedRect(ca: 0, sa: 1, halfWidth: w, halfHeight: h, cornerRadius: cr)
        #expect(abs(up.x) < 1e-6)
        #expect(abs(up.y - h) < 1e-6)
    }

    /// Corner points must sit on the corner arc, i.e. exactly `cr` from the
    /// arc centre — that is what makes the mailbox corners round rather than cut.
    @Test func rayRoundedRectCornersLieOnTheCornerArc() {
        let w: CGFloat = 100, h: CGFloat = 94, cr: CGFloat = 42
        let a = CGFloat.pi / 4
        let p = BuddyShape.rayRoundedRect(ca: cos(a), sa: sin(a), halfWidth: w, halfHeight: h, cornerRadius: cr)
        let centre = CGPoint(x: w - cr, y: h - cr)
        #expect(abs(hypot(p.x - centre.x, p.y - centre.y) - cr) < 1e-6)
    }

    @Test func rayRoundedRectStaysInsideItsBounds() {
        let engine = BotEngine()
        for i in 0..<360 {
            let a = CGFloat(i) * .pi / 180
            let p = BuddyShape.rayRoundedRect(ca: cos(a), sa: sin(a), halfWidth: 100, halfHeight: 94, cornerRadius: 42)
            #expect(abs(p.x) <= 100 + 1e-6)
            #expect(abs(p.y) <= 94 + 1e-6)
        }
    }
}
