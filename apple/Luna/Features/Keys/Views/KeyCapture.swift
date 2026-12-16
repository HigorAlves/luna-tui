import AppKit

/// Takes the next key press in Luna's windows, for a shortcut recorder. A key
/// pressed with no modifier is let through as typing — bound system-wide it
/// would swallow every press of that key — and Escape gives up.
///
/// While it listens every global shortcut Luna binds is held
/// (`ShortcutSuspension`), so pressing one records it rather than opening
/// the island or moving a window — and "already used by" can be said. They
/// come back when it stops: a key, Escape, `stop()` from the view's
/// `onDisappear`, or the recorder let go.
@MainActor
final class KeyCapture {
    private var monitor: Any?
    private let suspension: ShortcutSuspension

    init(suspension: ShortcutSuspension = .shared) {
        self.suspension = suspension
    }

    isolated deinit {
        stop()
    }

    /// Calls `done` once: with the combination, or nil for Escape.
    func start(_ done: @escaping @MainActor @Sendable (KeyboardShortcut?) -> Void) {
        // Listening again replaces the monitor; the shortcuts stay held.
        if let monitor { NSEvent.removeMonitor(monitor) } else { suspension.begin() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let escape = event.keyCode == 53
            guard escape || !held.isEmpty else { return event }
            let combo = escape ? nil : KeyboardShortcut(keyCode: event.keyCode, modifiers: held)
            // A monitor is not removed from inside its own handler.
            Task { @MainActor in
                self?.stop()
                done(combo)
            }
            return nil
        }
    }

    func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        suspension.end()
    }
}

/// Every global shortcut Luna binds — the island's, Writing's two, Ask
/// Luna's, every snapping key — held while a shortcut recorder listens, so the combination
/// pressed reaches the recorder instead of firing. Held while any recorder
/// listens, back when the last one stops.
@MainActor
final class ShortcutSuspension {

    /// Which shortcuts it holds is `Composition`'s to say: it names them all.
    static let shared = ShortcutSuspension(Composition.holdShortcuts)

    private let apply: @MainActor (Bool) -> Void
    /// Recorders listening now.
    private var listening = 0

    var isSuspended: Bool { listening > 0 }

    /// `apply` holds the shortcuts with true and lets them go with false.
    init(_ apply: @escaping @MainActor (Bool) -> Void) {
        self.apply = apply
    }

    func begin() {
        listening += 1
        if listening == 1 { apply(true) }
    }

    func end() {
        guard listening > 0 else { return }
        listening -= 1
        if listening == 0 { apply(false) }
    }
}
