import AppKit
import BuddyEngine

/// What the island does for the focus timer: the phase handover (a sound, the
/// buddy, the recap) and the Focus tab's own keys.
@MainActor
final class IslandFocusWiring {
    private unowned let host: IslandWindowController
    private var state: IslandState { host.state }
    private var s: IslandServices { host.services }
    /// The Focus tab's keys (↩, space), while it shows and the island has the keyboard.
    private var focusKeys: Int?
    private var focusKeyWatch: NSObjectProtocol?
    /// `takeKeys` makes the panel key, which says so at once: not taken twice.
    private var takingFocusKeys = false

    init(host: IslandWindowController) { self.host = host }

    /// A phase handover is the one moment the timer has to interrupt: the
    /// island peeks, a sound plays and the buddy reacts.
    ///
    /// The buddy is reached through BuddyController, never by posting a
    /// notification, and the engine itself knows nothing about either.
    func wirePomodoro() {
        self.s.pomodoro.onPhaseEnded = { [weak self] finished, next in
            guard let self else { return }
            if finished.isFocus {
                self.s.sounds.play("finish")
                // With event scenes on, the buddy comes out to say it.
                let config = self.s.pomodoro.config
                if self.s.scenes.focusEnded(minutes: Int(config.focusMinutes), breakMinutes: Int((config.duration(of: next) ?? 300) / 60),
                                                   breakRunning: config.autoChain) { return }
                self.state.buddy.emote(.proud)
            } else {
                self.s.sounds.play("pop")
                self.state.buddy.emote(.happy)
            }
            // A focus done opens the Focus tab on its recap: the break waits
            // for the ↩ there, and what quiet focus held is its "See the N
            // held". Not over an approval or a question that was already up.
            let pending = self.state.pendingApproval != nil || self.state.pendingQuestion != nil
            if finished.isFocus, FocusGate.recapOpens(requestPending: pending, heldWaiting: self.s.focus.waitingHeld().count) {
                self.host.open(to: .pomodoro)
                return
            }
            // Peek so the handover is noticed without stealing focus. reveal()
            // is a no-op unless the island is hidden, so this never interrupts
            // someone already looking at it.
            self.host.fsm.reveal()
            _ = next
        }
        // A focus running holds the island closed, not hidden (`holdsCompact`):
        // its bubble shows only there. One started with the island hidden
        // (from the window, the board) brings it out.
        host.observe { [weak self] in
            guard let self else { return }
            if self.s.pomodoro.isRunning, self.state.mode == .hidden { self.host.fsm.reveal() }
        }
    }

    /// The Focus tab's ↩ and space (`FocusKeys`), through `takeKeys` like
    /// every other taker: only while the tab shows and the island already has
    /// the keyboard (a click in it), so opening the tab never takes typing
    /// from the app in front. Given back as the tab goes.
    func wireFocusKeys() {
        host.observe { [weak self] in
            guard let self else { return }
            let shows = self.state.view == .pomodoro && self.state.mode == .expanded
            if shows, self.focusKeyWatch == nil {
                self.focusKeyWatch = NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: self.host.islandPanel, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.takeFocusKeys() }
                }
                if self.host.hasKeyboard { self.takeFocusKeys() }
            } else if !shows {
                if let watch = self.focusKeyWatch { NotificationCenter.default.removeObserver(watch) }
                self.focusKeyWatch = nil
                if let keys = self.focusKeys { self.host.releaseKeys(keys) }
                self.focusKeys = nil
            }
        }
    }

    private func takeFocusKeys() {
        guard !takingFocusKeys, state.view == .pomodoro, state.mode == .expanded,
              focusKeys.map({ !host.holdsKeys($0) }) ?? true else { return }
        takingFocusKeys = true
        defer { takingFocusKeys = false }
        focusKeys = host.takeKeys({ [weak self] code, modifiers in
            // Only on the Focus tab, open, with the keyboard: never a space or
            // a ↩ typed somewhere else while these keys were still held.
            guard let self, IslandKeyGate.focusKeys(panelIsKey: self.host.islandPanel.isKeyWindow,
                                                    mode: self.state.mode, view: self.state.view) else { return false }
            let engine = self.s.pomodoro, session = self.s.focus
            let screen = FocusScreen.of(phase: engine.phase, isRunning: engine.isRunning, focusInProgress: engine.focusInProgress,
                                        breakWaits: engine.breakWaits, hasRecap: session.recap != nil)
            switch FocusKeys.action(code: code, modifiers: modifiers, screen: screen) {
            case .startFocus?: session.startFocus(board: self.s.board.board, today: self.s.board.today)
            case .startBreak?: session.startBreak()
            case .toggle?: engine.toggle()
            case nil: return false
            }
            return true
        }, lost: { [weak self] in
            // A click in another app or in Luna's window: the keys go back,
            // until the panel is key again on the tab (`focusKeyWatch`).
            guard let self, let keys = self.focusKeys else { return }
            self.focusKeys = nil
            self.host.releaseKeys(keys)
        })
    }
}
