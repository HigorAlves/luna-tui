import Foundation
import QuartzCore

/// Reference box so a `@Sendable` completion closure can record calls.
final class Counter: @unchecked Sendable {
    private(set) var value = 0
    func bump() { value += 1 }
}

/// A clock a test moves by hand: it starts on the real one, so the engine's other timestamps agree with it.
final class ManualClock: @unchecked Sendable {
    private(set) var now = CACurrentMediaTime()
    func advance(by seconds: Double) { now += seconds }
}
