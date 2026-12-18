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

}
