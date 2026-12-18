import Testing
import Foundation
@testable import BuddyEngine

/// `BotProp` replaced string keys in the tween system. These pin the two things
/// that made strings unsafe: a key that addresses the wrong field, and a key
/// that addresses nothing at all.
@MainActor
struct BotPropTests {

    /// Two props on one pose field would move each other: writing through one prop must leave
    /// every other prop at its default.
    @Test func everyPropAddressesADistinctPoseField() {
        let defaults = BotPose()
        for (i, prop) in BotProp.allCases.enumerated() {
            var pose = BotPose()
            let marker = CGFloat(i + 1) * 1_000
            pose[keyPath: prop.keyPath] = marker
            #expect(pose[keyPath: prop.keyPath] == marker, "\(prop)")
            for other in BotProp.allCases where other != prop {
                #expect(pose[keyPath: other.keyPath] == defaults[keyPath: other.keyPath], "\(prop) also moved \(other)")
            }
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
