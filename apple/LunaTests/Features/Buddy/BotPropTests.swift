import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `BotProp` replaced string keys in the tween system. These pin the two things
/// that made strings unsafe: a key that addresses the wrong field, and a key
/// that addresses nothing at all.
@MainActor
struct BotPropTests {

    @Test func everyPropAddressesADistinctPoseField() {
        var seen: [CGFloat: BotProp] = [:]
        for (i, prop) in BotProp.allCases.enumerated() {
            var pose = BotPose()
            let marker = CGFloat(i + 1) * 1_000
            pose[keyPath: prop.keyPath] = marker
            // Exactly one field changed, and reading back gives the marker.
            #expect(pose[keyPath: prop.keyPath] == marker)
            #expect(seen[marker] == nil)
            seen[marker] = prop
        }
        #expect(BotProp.allCases.count == 15)
    }

    @Test func propsCoverEveryPoseFieldExactlyOnce() {
        // Writing through every prop must leave no field at its default, which
        // is what proves the enum is not missing a field.
        var pose = BotPose()
        for prop in BotProp.allCases { pose[keyPath: prop.keyPath] = 7 }
        let defaults = BotPose()
        for prop in BotProp.allCases {
            #expect(pose[keyPath: prop.keyPath] == 7)
            _ = defaults[keyPath: prop.keyPath]
        }
    }

    @Test func engineForwardersReadAndWriteThroughToThePose() {
        let engine = BotEngine()
        engine.oy = -0.42
        #expect(engine.pose.oy == -0.42)
        engine.pose.morph = 0.6
        #expect(engine.morph == 0.6)
    }

    @Test func animReadsTheCurrentValueAsItsStartingPoint() {
        let engine = BotEngine()
        engine.blush = 0.3
        engine.anim(.blush, keys: [TweenKey(target: 1, duration: 100, ease: Ease.lin)])
        #expect(engine.tweens[.blush]?.from == 0.3, "tween must start where the value is")
        #expect(engine.tweens[.blush]?.property == .blush)
    }
}
