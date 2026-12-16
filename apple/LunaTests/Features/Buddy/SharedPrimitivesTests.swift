import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The easing formulas and the superellipse sampler each existed in three
/// places. These tests pin the exact values *before* the duplicates are turned
/// into delegations, so "share the primitive" cannot quietly change a curve.
///
/// Note two traps this suite guards:
///  - `usEBack` used c1 = 1.70158 (`Ease.Overshoot.greeting`), NOT `Ease.back`'s
///    1.3 (`Overshoot.body`). Delegating to `Ease.back` would change the upload
///    animation.
///  - the three renderers keep *different* superellipse degrees on purpose
///    (CLAUDE.md); only the sampling code is shared, never the degree.
struct SharedPrimitivesTests {

    private let samples: [Double] = [0, 0.01, 0.25, 0.4999, 0.5, 0.5001, 0.75, 0.99, 1]

    // MARK: - Easing: the shared Ease must reproduce the old local formulas

    @Test func easeOutMatchesTheOldUsEOut() {
        for t in samples {
            let expected = 1 - pow(1 - t, 3)
            #expect(abs(Ease.out(t) - expected) < 1e-12)
        }
    }

    @Test func easeInMatchesTheOldUsEIn() {
        for t in samples {
            #expect(abs(Ease.easeIn(t) - (t * t * t)) < 1e-12)
        }
    }

    @Test func easeInOutMatchesTheOldUsEInOut() {
        for t in samples {
            let expected = t < 0.5 ? 4*t*t*t : 1 - pow(-2*t + 2, 3)/2
            #expect(abs(Ease.inOut(t) - expected) < 1e-12)
        }
    }

    @Test func backWithTheGreetingOvershootMatchesTheOldUsEBack() {
        for t in samples {
            let c1 = 1.70158, c3 = c1 + 1
            let expected = 1 + c3*pow(t-1, 3) + c1*pow(t-1, 2)
            #expect(abs(Ease.backOvershoot(t, Ease.Overshoot.greeting) - expected) < 1e-12)
        }
    }

    @Test func theTwoOvershootConstantsStayDistinct() {
        #expect(Ease.Overshoot.body == 1.3)
        #expect(Ease.Overshoot.greeting == 1.70158)
        #expect(Ease.Overshoot.body != Ease.Overshoot.greeting,
                "the body springs gently, the greeting keeps the classic curve")
    }

    // MARK: - lerp / clamp / seg

    @Test func lerpMatchesTheOldLocalCopies() {
        #expect(Ease.lerp(0, 10, 0) == 0)
        #expect(Ease.lerp(0, 10, 0.5) == 5)
        #expect(Ease.lerp(0, 10, 1) == 10)
        #expect(Ease.lerp(-4, 4, 0.25) == -2)
    }

    @Test func clampMatchesTheOldLocalCopies() {
        #expect(Ease.clamp(-1, 0, 1) == 0)
        #expect(Ease.clamp(0.5, 0, 1) == 0.5)
        #expect(Ease.clamp(2, 0, 1) == 1)
    }

    @Test func segMatchesTheOldUsSegAndGSeg() {
        for (t, a, b) in [(0.0, 0.0, 1.0), (0.5, 0.0, 1.0), (1.5, 0.0, 1.0),
                          (-1.0, 0.0, 1.0), (0.3, 0.2, 0.4)] {
            let expected = max(0, min(1, (t - a) / (b - a)))
            #expect(abs(Ease.seg(t, a, b) - expected) < 1e-12)
        }
    }

    // MARK: - Superellipse: BuddyShape must reproduce UploadCanvasView's inline sampler

    /// The superellipse as the drop's old body was sampled, written out longhand.
    private func referenceSuperellipse(rx: Double, ry: Double, n: Double,
                                       segments: Int) -> [CGPoint] {
        (0...segments).map { i in
            let a = Double(i)/Double(segments) * .pi*2
            // |x/rx|^n + |y/ry|^n = 1, walked by angle, each axis keeping its sign.
            let along = { (c: Double, r: Double) in copysign(r * pow(abs(c), 2/n), c) }
            return CGPoint(x: along(cos(a), rx), y: along(sin(a), ry))
        }
    }

    @Test func buddyShapeSamplesTheSameSuperellipseAsTheUploadRenderer() {
        // Sweep the whole morph range UploadCanvasView uses: n = 2.15 ... 5.5
        for m in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let n  = 2.15 + (5.5 - 2.15)*m
            let rx = 100 * (1.04 - 0.04*m)
            let ry = 100 * (0.97 - 0.03*m)

            let expected = referenceSuperellipse(rx: rx, ry: ry, n: n, segments: 96)
            let actual   = BuddyShape.superellipse(halfWidth: rx, halfHeight: ry,
                                                   degree: n, segments: 96)

            #expect(actual.count == expected.count)
            for (a, e) in zip(actual, expected) {
                #expect(abs(a.x - e.x) < 1e-9, "x mismatch at m=\(m)")
                #expect(abs(a.y - e.y) < 1e-9, "y mismatch at m=\(m)")
            }
        }
    }

    @Test func theSuperellipseClosesOnItself() {
        let pts = BuddyShape.superellipse(halfWidth: 50, halfHeight: 40,
                                          degree: 2.7, segments: 96)
        #expect(pts.count == 97, "0...segments is inclusive, so the first point repeats")
        #expect(abs(pts.first!.x - pts.last!.x) < 1e-9)
        #expect(abs(pts.first!.y - pts.last!.y) < 1e-9)
    }
}
