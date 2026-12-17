import AppKit

/// What focus asks of desks: `DeskService` live, a fake in tests.
@MainActor
protocol FocusDesks: AnyObject {
    /// Whether desk `id` is still saved: one deleted since it was chosen is
    /// not put out.
    func has(_ id: UUID) -> Bool
    /// The windows on screen now, kept in memory.
    func capture() -> DeskSnapshot
    /// Puts desk `id` out, after any put-back under way.
    func putOut(_ id: UUID)
    /// Up next offers to put `snapshot`'s windows back; nothing moves until
    /// it is pressed.
    func offerRestore(_ snapshot: DeskSnapshot)
    /// The windows Up next is offering back, taken off the offer; nil with
    /// none standing.
    func takeRestore() -> DeskSnapshot?
}

/// Hides and shows other apps by bundle ID: `RunningApps` live, a fake in tests.
@MainActor
protocol AppHiding {
    /// Hides the app. False when there was nothing to hide — not running, or
    /// hidden already — so nothing for focus to show again.
    func hide(_ bundleId: String) -> Bool
    func unhide(_ bundleId: String)
}

/// Focus puts a desk out: the Pomodoro's focus and the desks, in one moment.
///
/// The first focus of a run keeps the windows as they are (in memory, never
/// saved), and every focus puts out the desk chosen in Settings → Focus and
/// hides the apps chosen there. A break shows those apps again. Stop or
/// Reset shows them and has Up next offer the windows back as they were
/// before the run: nothing moves until that is pressed.
///
/// Only the apps focus itself hid are shown again — one the user had hidden
/// stays hidden — and Luna is never hidden. With no desk chosen, nothing
/// moves and nothing is offered: the windows are left where the user puts them.
@MainActor
final class FocusDesk {

    private let desks: any FocusDesks
    private let apps: any AppHiding
    private let deskID: @MainActor () -> UUID?
    private let hideList: @MainActor () -> [String]
    private let own: String?
    /// Window snapping on: off, a focus moves no window and hides no app.
    private let enabled: @MainActor () -> Bool

    /// Between the run's first focus and Stop or Reset.
    private(set) var inRun = false
    /// The windows before the run's first desk went out.
    private var before: DeskSnapshot?
    /// The apps this focus hid, to show again.
    private var hidden: [String] = []
    /// A desk the user named for the next focus ("focus on my Writing
    /// desk"): put out instead of Settings' one, that once.
    var nextDesk: UUID?

    init(desks: any FocusDesks, apps: any AppHiding,
         deskID: @escaping @MainActor () -> UUID?,
         hide: @escaping @MainActor () -> [String],
         own: String? = Bundle.main.bundleIdentifier,
         enabled: @escaping @MainActor () -> Bool = { true }) {
        self.desks = desks
        self.apps = apps
        self.deskID = deskID
        self.hideList = hide
        self.own = own
        self.enabled = enabled
    }

    /// Listens to `engine`'s focus, break and stop.
    func attach(to engine: PomodoroEngine) {
        engine.onFocusBegan = { [weak self] in self?.focusBegan() }
        engine.onBreakBegan = { [weak self] in self?.breakBegan() }
        engine.onStopped = { [weak self] in self?.stopped() }
    }

    func focusBegan() {
        // Snapping off: the focus is the timer's alone. What an earlier
        // focus hid still comes back at the break or Stop.
        guard enabled() else { nextDesk = nil; return }
        if !inRun {
            inRun = true
            // An offer still up from the last run holds the windows before
            // it: the ones to go back to. Taken, so Up next does not offer to
            // undo this focus's desk while it runs.
            before = desks.takeRestore()
        }
        let named = nextDesk
        nextDesk = nil
        if let id = named ?? deskID(), desks.has(id) {
            // Read before the desk moves anything: the put-back runs after.
            if before == nil { before = desks.capture() }
            desks.putOut(id)
        }
        for bundle in hideList() where bundle != own && !hidden.contains(bundle) {
            if apps.hide(bundle) { hidden.append(bundle) }
        }
    }

    func breakBegan() {
        showApps()
    }

    func stopped() {
        showApps()
        guard inRun else { return }
        inRun = false
        if let before { desks.offerRestore(before) }
        before = nil
    }

    private func showApps() {
        hidden.forEach(apps.unhide)
        hidden = []
    }
}

extension DeskService: FocusDesks {
    func has(_ id: UUID) -> Bool { desks.contains { $0.id == id } }
    func putOut(_ id: UUID) { startPutBack(id) }
}

#if !APPSTORE
/// The apps as macOS runs them. Direct build only: hiding another app is
/// acting on its windows.
struct RunningApps: AppHiding {
    func hide(_ bundleId: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { !$0.isHidden }
            .map { $0.hide() }
            .contains(true)
    }

    func unhide(_ bundleId: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).forEach { $0.unhide() }
    }
}
#endif
