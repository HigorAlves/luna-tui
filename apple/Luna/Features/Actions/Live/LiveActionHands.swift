import CoreGraphics
import Foundation

/// The hands a confirmed run acts with: snapping's one apply path, the
/// notch's shelf, the focus timer with its desk, and the saved desks — the
/// same paths the palette, ⌃⌥ keys and Settings use, never a second one.
///
/// Moving and parking another app's windows is direct build only: in the
/// App Store build a move reports `.notPermitted`, and focus still works.
@MainActor
final class LiveActionHands: ActionHands {

    private let snap: SnapService
    private let engine: PomodoroEngine

    init(snap: SnapService = .shared, engine: PomodoroEngine = .shared) {
        self.snap = snap
        self.engine = engine
    }

    func apply(rect: CGRect, to window: DraggedWindow) -> SnapController.Outcome {
        #if APPSTORE
        return .notPermitted
        #else
        return snap.coordinator?.apply(rect: rect, to: window) ?? .notPermitted
        #endif
    }

    /// The shelf keeps windows in the order they were parked: this one is
    /// last, and its ticket is what the run names it by.
    func park(_ window: DraggedWindow) -> Int? {
        #if APPSTORE
        return nil
        #else
        guard let shelf = snap.shelf, shelf.park(window) else { return nil }
        return shelf.parked.last?.ticket
        #endif
    }

    func bringBack(_ ticket: Int) -> Bool {
        #if APPSTORE
        return false
        #else
        return snap.shelf?.putBack(ticket: ticket) ?? false
        #endif
    }

    /// A focus, even from a break — running, or waiting for a press: the
    /// user asked to focus. The named desk goes out instead of Settings' one,
    /// and the run waits for it to be set out, so its moves are the run's
    /// own. A focus already running, or paused with its minutes banked, is
    /// the user's: nothing begins, and false says so.
    func startFocus(minutes: Int?, desk: UUID?) async -> Bool {
        if engine.phase == .shortBreak || engine.phase == .longBreak {
            // Paused first, so the skip waits in focus for the minutes asked.
            engine.pause()
            engine.skip()
        }
        guard !engine.isRunning, !engine.focusInProgress else { return false }
        snap.focusDesk?.nextDesk = desk
        engine.startFocus(minutes: minutes)
        guard engine.isRunning else {
            snap.focusDesk?.nextDesk = nil
            return false
        }
        _ = await snap.desks?.underWay?.value
        return true
    }

    func stopFocus() {
        engine.stop()
    }

    /// Stop has Up next offer the windows from before the focus
    /// (`FocusDesk.stopped`); an undo takes that offer at once.
    func restoreBeforeFocus() async {
        _ = await snap.desks?.startRestore()?.value
    }

    /// Read from the window server by its number, owners and frames only.
    func frame(of window: DraggedWindow) -> CGRect? {
        #if APPSTORE
        return nil
        #else
        return window.windowID.flatMap { WindowLookup.live.bounds(of: $0) }
        #endif
    }

    var shelfChanges: Int { snap.shelf?.changes ?? 0 }

    var focusRun: Int? { engine.focusID }

    /// On the next free key, under the name said or the next "Desk N".
    func saveDesk(name: String?) -> String? {
        guard let desks = snap.desks else { return nil }
        return desks.save(name: name ?? desks.nextName, slot: desks.nextFreeSlot)?.name
    }
}
