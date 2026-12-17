import AppKit
import LunaDesign

// MARK: - PointerRest

/// Whether the pointer has given the input loop anything to follow lately.
///
/// Fed once per tick. The closed island's loop steps down to the hidden rate
/// while this reports rest (`IslandWindowController.pollInterval`), and the
/// first tick that finds the pointer somewhere else, or anything `busy`, ends it.
struct PointerRest {
    /// How long the pointer stays put before it counts as resting.
    static let delay: TimeInterval = 2

    private var position: CGPoint?
    private var lastActivity: TimeInterval = 0

    /// `busy` is whatever needs the loop at full rate without the pointer
    /// moving: a button held, a drag of the buddy, a window being carried.
    mutating func isStill(at position: CGPoint, busy: Bool, now: TimeInterval) -> Bool {
        if busy || position != self.position {
            self.position = position
            lastActivity = now
        }
        return now - lastActivity >= Self.delay
    }
}

// MARK: - PointerPoll

/// The island's input loop: which rate it runs at, and the timer that runs it.
/// `pollInterval(for:pointerStill:)` is the one place that decides the rate
/// (`IdleCostTests` pins it).
@MainActor
final class PointerPoll {
    /// Which mode the timer was scheduled for, so the rate is only re-armed
    /// when it actually needs to change.
    private(set) var mode: IslandMode = .hidden
    /// Whether it was scheduled for a pointer at rest, for the same reason.
    private(set) var pointerStill = false
    private var rest = PointerRest()
    private var timer: Timer?

    var isArmed: Bool { timer != nil }

    /// How often the input loop needs to run in a given island mode.
    ///
    /// SPEC section 1 asks for a 60 Hz `ignoresMouseEvents` toggle, but while the
    /// island is hidden the only thing that matters is whether the cursor entered
    /// the notch rect — hover-wake does not need per-frame resolution. Stepping
    /// down to 10 Hz there is what makes "hidden is ~0% CPU" (SPEC section 12)
    /// and the 60 Hz rule coexist.
    ///
    /// The closed island steps down the same way once the pointer rests
    /// (`PointerRest`). Every tick there re-read a pointer that had not moved,
    /// and with the buddy's frame clock stopped that was the app's whole idle
    /// floor: 60 wakeups a second for as long as the island sat closed. An open
    /// island never steps down — hover on the buddy is read per frame, and the
    /// tick is what moves the drag ghost when the drag's own events do not.
    nonisolated static func pollInterval(for mode: IslandMode, pointerStill: Bool = false) -> TimeInterval {
        switch mode {
        case .hidden:   return 1.0 / 10.0
        case .compact:  return pointerStill ? 1.0 / 10.0 : 1.0 / 60.0
        case .expanded: return 1.0 / 60.0
        }
    }

    func schedule(for mode: IslandMode, tick: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        self.mode = mode
        let interval = Self.pollInterval(for: mode, pointerStill: pointerStill)
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            // The timer runs on the main run loop, so this is already the main
            // actor. assumeIsolated states that; a Task here would allocate
            // 60 times a second forever.
            MainActor.assumeIsolated { tick() }
        }
        // Nothing the loop does needs a wakeup of its own to the millisecond: a
        // tenth of slack lets the system fire it along with other timers.
        timer.tolerance = interval * 0.1
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Steps the loop down once the pointer gives it nothing to follow, and back
    /// up on the first tick that sees it move or a button go down — one slow
    /// tick at most, while the pointer is still on its way to the notch.
    /// `busy` is whatever is followed per tick; `reschedule` re-arms the timer.
    func update(pointer: NSPoint, busy: Bool, reschedule: () -> Void) {
        let still = rest.isStill(at: pointer, busy: busy, now: CACurrentMediaTime())
        guard still != pointerStill else { return }
        let armed = Self.pollInterval(for: mode, pointerStill: pointerStill)
        pointerStill = still
        if Self.pollInterval(for: mode, pointerStill: still) != armed {
            reschedule()
        }
    }
}
