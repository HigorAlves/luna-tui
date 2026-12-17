import CoreGraphics
import Foundation

/// What a run moves windows, parks them and starts focus with: the app's own
/// paths in `LiveActionHands`, fakes in tests.
@MainActor protocol ActionHands: AnyObject {
    /// The one apply path (`SnapCoordinator.apply(rect:to:)`).
    func apply(rect: CGRect, to window: DraggedWindow) -> SnapController.Outcome
    /// Parks the window in the notch: its ticket on the shelf
    /// (`ParkedShelf.Parked.ticket`), nil when it would not go.
    func park(_ window: DraggedWindow) -> Int?
    /// The parked window with this ticket, wherever it sits on the shelf
    /// now; false when it is no longer there.
    func bringBack(_ ticket: Int) -> Bool
    /// Starts a focus, and waits for a desk it puts out to be set out, so
    /// those moves are the run's own. False when none began: one already
    /// runs, and it is not the run's to undo.
    func startFocus(minutes: Int?, desk: UUID?) async -> Bool
    func stopFocus()
    /// The windows back as they were before the focus began.
    func restoreBeforeFocus() async
    /// The windows as they are, as a desk; the name it was saved under.
    func saveDesk(name: String?) -> String?
    /// Where this window is now, read once as ⌃⌥Z arrives; nil when it
    /// can't be told.
    func frame(of window: DraggedWindow) -> CGRect?
    /// Counts every change to the shelf (`ParkedShelf.changes`).
    var shelfChanges: Int { get }
    /// The focus running now (`PomodoroEngine.focusID`); nil when none.
    var focusRun: Int? { get }
}

/// Carries out a plan the user confirmed — never anything else — and keeps
/// one undo for all of it.
///
/// One window per main-actor turn (`DeskService.putBack`'s pattern): each
/// move is a few synchronous AX round trips, and the island keeps drawing
/// between them. A Luna Action is not a snap, so it offers no Fill the rest.
@MainActor final class ActionRunner {

    struct RunResult: Equatable, Sendable {
        var moved = 0
        /// The apps whose window would not go, by name.
        var failed: [String] = []
        var parked = 0
        var broughtBack = 0
        var focusStarted = false
        var focusStopped = false
        /// The name a desk was saved under.
        var savedDesk: String?
    }

    /// What one run did, as its undo walks it back. A saved desk is kept,
    /// and a window brought back stays out: undo puts back what moved.
    struct Group {
        /// Each window as the run left it, and the frame it had before.
        var moved: [(window: DraggedWindow, from: CGRect)] = []
        /// The tickets of the windows the run parked: found on the shelf as
        /// undo reaches them, whatever came off it since.
        var parked: [Int] = []
        /// The run began a focus: undo stops it and puts the windows back.
        var startedFocus = false
        /// When the run ended, and what the shelf and the focus were then:
        /// what tells whether undo still applies.
        var madeAt = Date.distantPast
        var shelfChanges = 0
        var focusRun: Int?

        var isEmpty: Bool { moved.isEmpty && parked.isEmpty && !startedFocus }
    }

    /// How long ⌃⌥Z is the group's: after that it is Snapping's per-window
    /// undo again. Checked as the key arrives, so nothing runs meanwhile.
    nonisolated static let lifetime: TimeInterval = 10 * 60
    /// How far a window may sit from where the run left it and still be
    /// taken as not moved: apps round their frames.
    nonisolated static let slack: CGFloat = 2

    private(set) var lastGroup: Group?
    /// Moving windows: a move heard meanwhile is the run's own.
    private(set) var isRunning = false
    private let hands: ActionHands
    private let pause: @MainActor () async -> Void
    private let now: @MainActor () -> Date

    init(hands: ActionHands, pause: @escaping @MainActor () async -> Void = { await Task.yield() },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.hands = hands
        self.pause = pause
        self.now = now
    }

    /// Whether ⌃⌥Z or the done view's Undo has a group to put back: one the
    /// world has not moved on from. Snaps end it as they happen
    /// (`invalidate`); the rest is read here, as the key arrives — its
    /// lifetime, a window moved by hand, the shelf changed under what it
    /// parked, the focus it began ended or followed by another.
    var canUndo: Bool {
        guard !isRunning, let group = lastGroup, !group.isEmpty else { return false }
        return isLive(group)
    }

    private func isLive(_ group: Group) -> Bool {
        guard now().timeIntervalSince(group.madeAt) < Self.lifetime else { return false }
        if !group.parked.isEmpty, hands.shelfChanges != group.shelfChanges { return false }
        if group.startedFocus, hands.focusRun != group.focusRun { return false }
        return group.moved.allSatisfy { entry in
            guard let at = hands.frame(of: entry.window) else { return true }
            return Self.near(at, entry.window.frame)
        }
    }

    nonisolated static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack
            && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }

    /// Carries out the plan: its moves in order, then parking, bringing
    /// back, the focus and saving a desk. A window its app would not move is
    /// named, and the rest still go.
    func run(_ plan: ActionPlan) async -> RunResult {
        isRunning = true
        defer { isRunning = false }
        var result = RunResult()
        var group = Group()
        var acts = 0
        // A turn between window acts, never before the first.
        func turn() async {
            if acts > 0 { await pause() }
            acts += 1
        }

        for move in plan.moves {
            await turn()
            let window = Self.dragged(move.window)
            if let landing = hands.apply(rect: move.to, to: window).landing {
                var landed = window
                landed.frame = landing.rect
                group.moved.append((landed, move.window.frame))
                result.moved += 1
            } else {
                result.failed.append(move.window.appName)
            }
        }
        for window in plan.park {
            await turn()
            if let ticket = hands.park(Self.dragged(window)) {
                group.parked.append(ticket)
                result.parked += 1
            } else {
                result.failed.append(window.appName)
            }
        }
        // Each by its ticket, so a window put back or gone since the preview
        // never sends another in its place.
        var seen = Set<Int>()
        for ticket in plan.bringBack where seen.insert(ticket).inserted {
            await turn()
            if hands.bringBack(ticket) { result.broughtBack += 1 }
        }
        switch plan.focus {
        case .start(let minutes, let desk)?:
            let started = await hands.startFocus(minutes: minutes, desk: desk)
            group.startedFocus = started
            result.focusStarted = started
        case .stop?:
            hands.stopFocus()
            result.focusStopped = true
        case nil:
            break
        }
        if let name = plan.saveDesk {
            result.savedDesk = hands.saveDesk(name: name)
        }
        group.madeAt = now()
        group.shelfChanges = hands.shelfChanges
        group.focusRun = group.startedFocus ? hands.focusRun : nil
        lastGroup = group.isEmpty ? nil : group
        return result
    }

    private static func dragged(_ window: WorldSnapshot.Window) -> DraggedWindow {
        DraggedWindow(id: Int(window.pid), frame: window.frame, windowID: window.windowID)
    }

    /// Puts the last group back, newest first, through the same path; false
    /// when there is none (never run, undone already, or another snap since).
    func undo() async -> Bool {
        guard canUndo, let group = lastGroup else {
            lastGroup = nil
            return false
        }
        isRunning = true
        defer { isRunning = false }
        lastGroup = nil
        // Newest first: the focus, what was parked, then the moves.
        if group.startedFocus {
            hands.stopFocus()
            await hands.restoreBeforeFocus()
        }
        var acts = 0
        for ticket in group.parked.reversed() {
            if acts > 0 { await pause() }
            acts += 1
            _ = hands.bringBack(ticket)
        }
        for entry in group.moved.reversed() {
            if acts > 0 { await pause() }
            acts += 1
            _ = hands.apply(rect: entry.from, to: entry.window)
        }
        return true
    }

    /// Another snap moved a window: the group's frames are no longer what
    /// undo would put back. The run's own moves, heard the same way, are not.
    func invalidate() {
        guard !isRunning else { return }
        lastGroup = nil
    }
}
