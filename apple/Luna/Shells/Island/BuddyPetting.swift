import AppKit
import BuddyEngine

/// The buddy under the pointer: resting on it earns a blink and, after a
/// while, a heart; the third slap in a row makes it dizzy for a moment.
@MainActor
final class BuddyPetting {
    private unowned let host: IslandWindowController
    private var state: IslandState { host.state }
    private var s: IslandServices { host.services }
    private var petting = Petting()
    /// The end of the dizzy spell after three slaps.
    private var dizzyRecovery: Task<Void, Never>?

    init(host: IslandWindowController) { self.host = host }

    /// Where the pointer rests on the buddy, and when it last got a heart.
    private struct Petting {
        var onBuddy = false
        var since = CGPoint.zero
        var lastHeart: CFTimeInterval = 0
        var heart: Task<Void, Never>?
        /// A heart at most this often, however long the pointer stays.
        static let heartEvery: CFTimeInterval = 6
        /// How long the pointer rests, within `wander` points, before one.
        static let heartAfter: Duration = .seconds(1.9)
        static let wander: CGFloat = 40
    }

    /// A press on the island ends any resting on the buddy.
    func pressBegan() {
        petting.heart?.cancel()
        petting.onBuddy = false
    }

    /// The pointer on the buddy: it blinks and its eyes widen at once, and a
    /// heart comes if the pointer stays a while. Moving off ends it; moving
    /// about on it starts the wait again.
    func pet(onBuddy: Bool, pointer: CGPoint) {
        switch (petting.onBuddy, onBuddy) {
        case (false, true):
            petting.onBuddy = true
            guard CACurrentMediaTime() - petting.lastHeart > Petting.heartEvery else { return }
            petting.since = pointer
            state.buddy.blink()
            state.buddy.setEyeScaleTarget(1.08)
            self.s.sounds.play("hover")
            awaitHeart()
        case (true, false):
            stopPetting()
        case (true, true) where hypot(pointer.x - petting.since.x, pointer.y - petting.since.y) > Petting.wander:
            petting.since = pointer
            awaitHeart()
        default:
            break
        }
    }

    private func awaitHeart() {
        petting.heart?.cancel()
        petting.heart = Task { [weak self] in
            try? await Task.sleep(for: Petting.heartAfter)
            guard !Task.isCancelled, let self, self.petting.onBuddy, self.state.stateOverride == nil,
                  CACurrentMediaTime() - self.petting.lastHeart > Petting.heartEvery else { return }
            self.petting.lastHeart = CACurrentMediaTime()
            self.state.buddy.emote(.love)
            self.s.sounds.play("love")
        }
    }

    private func stopPetting() {
        petting.onBuddy = false
        petting.heart?.cancel()
        state.buddy.setEyeScaleTarget(1)
    }

    // MARK: - Dizzy

    /// The third slap: the island shows the dizzy buddy for 3.3 s, then goes
    /// back to what it was showing.
    func handleDizzy() {
        let before = state.view
        state.stateOverride = .dizzy
        host.expand(to: .confused)
        dizzyRecovery?.cancel()
        dizzyRecovery = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.3))
            guard !Task.isCancelled, let self else { return }
            self.state.stateOverride = nil
            if self.state.view == .confused { self.state.setView(before == .confused ? self.host.defaultView() : before) }
            self.state.buddy.emote(.happy)
        }
    }
}
