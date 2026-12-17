import Foundation
import Observation

/// When the island opens, closes and hides, as four states and the inputs
/// that move between them: the pointer, a click, the greeting ending, a
/// session speaking. It knows nothing of windows or `IslandState`; the
/// controller listens through `onTransition` and does the moving.
///
/// Observable for one property, `homeCollapseDue`: the island's countdown
/// bar draws from it. Everything else is ignored — the controller applies its
/// settings from inside an observation of `IslandState`, and would otherwise
/// be re-run by every change of state here.
@MainActor
@Observable
final class IslandStateMachine {

    enum State: Equatable {
        /// Only the notch: nobody has been there for a while.
        case hidden
        /// The closed island, the notch with its two ears.
        case compact
        /// Open.
        case home
        /// Open on the buddy's greeting, at launch or after a long absence.
        case greeting
    }

    @ObservationIgnored private(set) var state: State = .hidden

    /// Told of every change of state: from, to.
    @ObservationIgnored var onTransition: ((State, State) -> Void)?

    /// True while the island must not close on its own: an approval or a
    /// question waiting, a finished task pinned. The idle collapse waits.
    @ObservationIgnored var holdsOpen: () -> Bool = { false }

    /// True while the closed island still has something to say: a session at
    /// work, an approval or a question waiting. Absence does not hide it then
    /// — it would take with it the one sign that Claude is busy, or waiting
    /// on the user, and bring it back with a sound at the next event.
    @ObservationIgnored var holdsCompact: () -> Bool = { false }

    /// Seconds an open island waits, the pointer gone, before it closes.
    @ObservationIgnored var homeToCompactDelay: TimeInterval = 15
    /// Seconds a closed island waits, nobody there, before it hides.
    @ObservationIgnored var compactToHiddenDelay: TimeInterval = 60
    /// After the greeting's last frame, with no pointer on it: just long
    /// enough for the canvas to fold away first.
    @ObservationIgnored var greetAutoCollapseDelay: TimeInterval = 0.54
    /// How long a greeting the pointer is resting on stays.
    @ObservationIgnored var greetHoverCollapseDelay: TimeInterval = 10

    /// Applies the two user-facing Settings dials to the two delays they name.
    ///
    /// "Close the island after N seconds idle" (`IslandState.autoCloseInterval`) is
    /// home → compact; "Hide the buddy after N minutes away" (`absenceInterval`) is
    /// compact → hidden. Both fields had UI and a UserDefaults round-trip but
    /// nothing read them, so the island always used the hard-coded 15s / 60s.
    /// Clamped to 1s: a 0 here would collapse the island the instant the pointer
    /// leaves it.
    func applySettings(autoClose: TimeInterval, absence: TimeInterval) {
        let wasClosing = closesWhenIdle
        closesWhenIdle       = autoClose > 0
        homeToCompactDelay   = max(1, autoClose)
        compactToHiddenDelay = max(1, absence)
        if !closesWhenIdle {
            cancelHomeCollapse()
        } else if !wasClosing, state == .home {
            scheduleHomeCollapse()   // it holds open while hovered, as always
        }
    }

    /// Auto-close set to Off (0): an open island stays open until left closed.
    @ObservationIgnored private(set) var closesWhenIdle = true

    /// Where an alarm waits for its time: the main queue. A test swaps it for one it rings by hand.
    typealias Schedule = (DispatchTime, DispatchWorkItem) -> Void
    @ObservationIgnored var schedule: Schedule = { DispatchQueue.main.asyncAfter(deadline: $0, execute: $1) }

    /// A step the machine takes later unless something comes first. It stays
    /// set after it has fired, until it is cancelled or set again.
    private struct Alarm {
        private var work: DispatchWorkItem?
        var isSet: Bool { work != nil }

        mutating func set(at due: DispatchTime, via schedule: Schedule, _ ring: @escaping @MainActor () -> Void) {
            work?.cancel()
            let item = DispatchWorkItem { MainActor.assumeIsolated(ring) }
            work = item
            schedule(due, item)
        }

        mutating func cancel() {
            work?.cancel()
            work = nil
        }
    }

    @ObservationIgnored private var hideAlarm = Alarm()
    @ObservationIgnored private var closeAlarm = Alarm()
    @ObservationIgnored private var greetAlarm = Alarm()

    /// When the pending compact → hidden is due; nil when none is pending.
    /// `reveal()` moves it instead of re-arming the timer, since a session at
    /// work sends several events a second: the timer, finding it later than
    /// it was armed for, waits out the rest.
    @ObservationIgnored private(set) var compactHideDue: DispatchTime?
    /// When the pending home → compact is due; nil when none is pending —
    /// the pointer is on the island, auto-close is off, the island is closed.
    /// The countdown bar runs out at this moment: what it used to count from
    /// was set when the island opened, not when the pointer left, so the bar
    /// and the close disagreed.
    private(set) var homeCollapseDue: DispatchTime?

    // MARK: - What moves it

    /// Luna started (or the debug menu asked for the greeting again).
    func launch() {
        cancelTimers()
        transition(to: .greeting)
    }

    /// The pointer came onto the island: whatever was about to close or hide
    /// it waits, and a hidden island comes back.
    func mouseEntered() {
        switch state {
        case .hidden:
            cancelTimers()
            transition(to: .compact)
        case .compact:
            hideAlarm.cancel()
            compactHideDue = nil
        case .home:
            cancelHomeCollapse()
        case .greeting:
            // Someone is watching: the greeting stays a while.
            scheduleGreetCollapse(after: greetHoverCollapseDelay)
        }
    }

    /// The pointer left the island: the closing and hiding delays start.
    func mouseLeft() {
        switch state {
        case .hidden:
            break
        case .compact:
            scheduleCompactHide()
        case .home:
            scheduleHomeCollapse()
        case .greeting:
            // Leaving cuts the greeting short, however long it was to stay.
            greetAlarm.cancel()
            transition(to: .compact)
        }
    }

    /// A click on the closed island opens it.
    func click() {
        guard state == .compact else { return }
        cancelTimers()
        transition(to: .home)
    }

    /// The greeting's animation reached its end (≈ 4.1 s). It folds away
    /// shortly after — unless the pointer is on it, whose longer wait stands.
    func greetComplete() {
        guard state == .greeting, !greetAlarm.isSet else { return }
        scheduleGreetCollapse(after: greetAutoCollapseDelay)
    }

    private func scheduleGreetCollapse(after delay: TimeInterval) {
        greetAlarm.set(at: .now() + delay, via: schedule) { [weak self] in
            guard let self, self.state == .greeting else { return }
            self.transition(to: .compact)
        }
    }

    /// The island was opened by something other than a click — a Claude Code
    /// alert, the buddy speaking up about GitHub. It is already open on the view
    /// that asked, so this follows along silently and starts the idle collapse.
    func openedElsewhere(hovering: Bool) {
        cancelTimers()
        state = .home
        if !hovering { scheduleHomeCollapse() }
    }

    /// The island was closed directly (Escape, a button, a finished pin).
    /// Follows along silently, so a click opens it again.
    func closedElsewhere(hovering: Bool) {
        cancelTimers()
        state = .compact
        if !hovering { scheduleCompactHide() }
    }

    /// A session spoke (`IslandState.syncMode`): a hidden island comes back,
    /// closed, and goes on to hide in its own time.
    ///
    /// Already compact, a pending hide starts its delay over: a session at
    /// work is not absence, and hiding under it would only bring the island
    /// back at its next event. A hide the pointer cancelled by resting here
    /// stays cancelled, or the island would leave from under it.
    func reveal() {
        switch state {
        case .hidden:
            cancelTimers()
            transition(to: .compact)
            scheduleCompactHide()
        case .compact:
            if compactHideDue != nil { compactHideDue = .now() + compactToHiddenDelay }
        case .home, .greeting:
            break
        }
    }

    // MARK: - Its delays

    private func scheduleCompactHide() {
        armCompactHide(due: .now() + compactToHiddenDelay)
    }

    private func armCompactHide(due: DispatchTime) {
        compactHideDue = due
        hideAlarm.set(at: due, via: schedule) { [weak self] in
            guard let self, self.state == .compact else { return }
            // Pushed back since this was armed: wait out the rest.
            if let later = self.compactHideDue, later > .now() {
                self.armCompactHide(due: later)
            } else if self.holdsCompact() {
                self.armCompactHide(due: .now() + self.compactToHiddenDelay)
            } else {
                self.compactHideDue = nil
                self.transition(to: .hidden)
            }
        }
    }

    private func scheduleHomeCollapse() {
        cancelHomeCollapse()
        guard closesWhenIdle else { return }
        let due = DispatchTime.now() + homeToCompactDelay
        closeAlarm.set(at: due, via: schedule) { [weak self] in
            guard let self, self.state == .home else { return }
            if self.holdsOpen() {
                self.scheduleHomeCollapse()
            } else {
                self.homeCollapseDue = nil
                self.transition(to: .compact)
            }
        }
        // The timer keeps turning while something holds the island open, but
        // that is not a close on its way: the bar would count down to one
        // that never happens, again and again.
        if !holdsOpen() { homeCollapseDue = due }
    }

    private func cancelHomeCollapse() {
        closeAlarm.cancel()
        // Only written when it changes: the bar is redrawn by a write.
        if homeCollapseDue != nil { homeCollapseDue = nil }
    }

    func cancelTimers() {
        hideAlarm.cancel()
        compactHideDue = nil
        cancelHomeCollapse()
        greetAlarm.cancel()
    }

    private func transition(to next: State) {
        guard next != state else { return }
        let previous = state
        state = next
        onTransition?(previous, next)
    }
}
