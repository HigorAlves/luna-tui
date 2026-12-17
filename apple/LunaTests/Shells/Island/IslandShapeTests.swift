import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign

/// `IslandShape` hand-wrote a 4-deep nested `AnimatablePair` with manual index
/// unpacking (`newValue.first.first.first`). The `@Animatable` macro synthesizes
/// the same conformance, so these tests pin the round-trip and the halfway
/// interpolation to prove the swap is behaviour-preserving.
struct IslandShapeTests {

    @Test func animatableDataRoundTripsAllFourProperties() {
        var shape = IslandShape(width: 100, height: 40, cornerRadius: 12, topRadius: -8)
        let packed = shape.animatableData
        shape.animatableData = packed
        #expect(shape.width == 100)
        #expect(shape.height == 40)
        #expect(shape.cornerRadius == 12)
        #expect(shape.topRadius == -8)
    }

    @Test func halfwayInterpolationMovesEveryProperty() {
        var a = IslandShape(width: 0,   height: 0,  cornerRadius: 0,  topRadius: 0)
        let b = IslandShape(width: 200, height: 80, cornerRadius: 20, topRadius: 16)

        // The standard VectorArithmetic midpoint: a*0.5 + b*0.5
        var mid = a.animatableData
        mid.scale(by: 0.5)
        var half = b.animatableData
        half.scale(by: 0.5)
        mid += half
        a.animatableData = mid

        #expect(a.width == 100)
        #expect(a.height == 40)
        #expect(a.cornerRadius == 10)
        #expect(a.topRadius == 8)
    }

    @Test func theNegativeTopRadiusConventionSurvivesInterpolation() {
        // topRadius < 0 means concave ear cutouts; the sign must interpolate,
        // not be clamped, or the compact->expanded morph breaks.
        var a = IslandShape(width: 100, height: 40, cornerRadius: 10, topRadius: -10)
        let b = IslandShape(width: 100, height: 40, cornerRadius: 10, topRadius: 10)

        var mid = a.animatableData
        mid.scale(by: 0.5)
        var half = b.animatableData
        half.scale(by: 0.5)
        mid += half
        a.animatableData = mid

        #expect(a.topRadius == 0, "halfway between -10 and 10 is the sharp-corner transient")
    }

    @Test func magnitudeSquaredCountsAllFourProperties() {
        let shape = IslandShape(width: 2, height: 0, cornerRadius: 0, topRadius: 0)
        #expect(shape.animatableData.magnitudeSquared == 4)

        let all = IslandShape(width: 1, height: 1, cornerRadius: 1, topRadius: 1)
        #expect(all.animatableData.magnitudeSquared == 4,
                "all four properties must participate, not just the nested pair's head")
    }
}
