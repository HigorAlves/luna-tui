import Foundation
import CoreGraphics
import Observation

/// How often the main buddy's picture needs redrawing, where SwiftUI can see
/// it: the engine is not observable, and its canvas must re-read its schedule
/// when — and only when — this changes.
@MainActor
@Observable
public final class BuddyFrames {
    public fileprivate(set) var demand: FrameDemand = .display

    public init() {}

    /// Follows an engine of its own: a buddy drawn outside the island
    /// (`BuddyPreviewView`) paces its canvas the same way.
    public init(following engine: BotEngine) {
        demand = engine.frameDemand
        engine.onFrameDemandChange = { [self] in self.demand = $0 }
    }
}

/// The one way to command the buddy.
///
/// Owns the main `BotEngine` and exposes the buddy's vocabulary as methods.
/// Everything here used to be a `NotificationCenter` broadcast picked up by
/// whichever canvas happened to be mounted, which meant commands were silently
/// dropped when none was, arrived in no defined order, and could not be tested.
///
/// Mini bots (agent pills) keep their own engines — they are decorative and have
/// no commands sent to them.
@MainActor
public final class BuddyController {
    public let engine = BotEngine()
    public let frames = BuddyFrames()

    /// Fires when the user slaps the buddy three times. The island uses it to show
    /// the confused view and schedule recovery.
    public var onDizzy: (() -> Void)?

    public init() {
        engine.onDizzy = { [weak self] in self?.onDizzy?() }
        engine.onFrameDemandChange = { [frames] in frames.demand = $0 }
    }

    // MARK: - Emotes and reactions

    /// Plays an emote for its own length, or for `duration` seconds.
    public func emote(_ emote: BotEmote, duration: Double? = nil, silent: Bool = false) {
        engine.triggerEmote(emote, duration: duration, silent: silent)
    }

    /// A wave with whatever the buddy waves with.
    public func wave() { engine.wave() }

    public func slap()  { engine.slap() }
    public func blink() { engine.blink() }
    public func gulp()  { engine.gulp() }

    // MARK: - Greeting

    func greet()          { engine.greet() }
    func interruptGreet() { engine.interruptGreet() }

    // MARK: - Mailbox morph

    /// Morphs the body between blob (0) and mailbox (1). Closing is slower than
    /// opening, matching the prototype.
    public func morph(to target: CGFloat) {
        engine.anim(.morph, keys: [
            TweenKey(target: target, duration: target > 0.5 ? 550 : 650, ease: Ease.inOut),
        ])
    }

    /// Hard-resets the morph with no animation, for when the island collapses.
    public func resetMorph() {
        engine.tweens.removeValue(forKey: .morph)
        engine.locks.remove(.morph)
        engine.morph = 0
    }

    // MARK: - Pose targets

    /// Eye-scale target — 1.08 while the pointer hovers, 1 otherwise.
    public func setEyeScaleTarget(_ value: CGFloat) { engine.tgEs = value }
}
