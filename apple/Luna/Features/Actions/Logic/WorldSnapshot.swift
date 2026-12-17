import CoreGraphics
import Foundation

/// What `RequestPlanner` plans against: the windows on screen, by owner and
/// frame only, the displays, the saved desks, what is parked and whether a
/// focus runs. Taken once per request, so a plan is made against one still
/// picture of the desktop rather than a world moving under it.
///
/// Everything is in the y-down space `WindowGrid` and Accessibility share
/// (`DesktopSpace`).
struct WorldSnapshot: Equatable, Sendable {

    /// A window as an action sees it. There is no title: an action names a
    /// window by its app, so it has nowhere to keep one (`RequestPlannerTests`
    /// pins the fields, as `WindowLookupTests` does for the window list).
    struct Window: Equatable, Sendable {
        var pid: pid_t
        var windowID: CGWindowID
        var bundleId: String?
        var appName: String
        var frame: CGRect
    }

    /// A window on the shelf: its app, and the ticket a bring-back names it
    /// by (`ParkedShelf.Parked.ticket`), so the run finds it wherever it
    /// sits by then.
    struct Parked: Equatable, Sendable {
        var ticket: Int
        var appName: String
    }

    /// Front to back, as the window server lists them.
    var windows: [Window]
    /// Each display's usable area: the menu bar and Dock already left out.
    var displays: [CGRect]
    var desks: [DeskSummary]
    /// The moves putting each desk back would make on these windows now.
    var deskMoves: [UUID: [PlannedMove]] = [:]
    /// The parked windows, in the shelf's order.
    var parked: [Parked] = []
    /// A focus is in progress, running or paused (`PomodoroEngine.focusInProgress`).
    var focusRunning = false
    /// Settings → Snapping's gap, between windows and at the edges.
    var padding: CGFloat
    /// Settings → Snapping → Portrait thirds: a third on a tall display is a row.
    var portraitThirds = true
    /// Accessibility is granted, so windows can move.
    var canMoveWindows: Bool
    /// The App Store build, which cannot move another app's windows at all.
    var appStore = false
    /// Settings → Snapping → Enable window snapping. Off, a focus puts no
    /// desk out (`FocusDesk`).
    var snappingOn = true

    init(windows: [Window], displays: [CGRect], desks: [DeskSummary], deskMoves: [UUID: [PlannedMove]] = [:],
         parked: [Parked] = [], focusRunning: Bool = false, padding: CGFloat, portraitThirds: Bool = true,
         canMoveWindows: Bool, appStore: Bool = false, snappingOn: Bool = true) {
        self.windows = windows
        self.displays = displays
        self.desks = desks
        self.deskMoves = deskMoves
        self.parked = parked
        self.focusRunning = focusRunning
        self.padding = padding
        self.portraitThirds = portraitThirds
        self.canMoveWindows = canMoveWindows
        self.appStore = appStore
        self.snappingOn = snappingOn
    }

    /// From the window list Fill the rest reads: ordinary windows of regular
    /// apps only, so the Dock, menu extras and helpers are never arranged.
    init(candidates: [CandidateWindow], displays: [CGRect], desks: [DeskSummary], deskMoves: [UUID: [PlannedMove]] = [:],
         parked: [Parked] = [], focusRunning: Bool = false, padding: CGFloat, portraitThirds: Bool = true,
         canMoveWindows: Bool, appStore: Bool = false, snappingOn: Bool = true) {
        let windows = candidates
            .filter { $0.layer == 0 && $0.isRegularApp }
            .map { Window(pid: $0.pid, windowID: $0.windowID, bundleId: $0.bundleId, appName: $0.ownerName, frame: $0.bounds) }
        self.init(windows: windows, displays: displays, desks: desks, deskMoves: deskMoves, parked: parked,
                  focusRunning: focusRunning, padding: padding, portraitThirds: portraitThirds,
                  canMoveWindows: canMoveWindows, appStore: appStore, snappingOn: snappingOn)
    }

    /// The display under the front window, where "my windows" are; the first
    /// display with no window open.
    var frontDisplay: CGRect? {
        windows.first.flatMap(display(of:)) ?? displays.first
    }

    /// The display holding a window's centre, or the one it overlaps most.
    func display(of window: Window) -> CGRect? {
        let centre = CGPoint(x: window.frame.midX, y: window.frame.midY)
        if let holding = displays.first(where: { $0.contains(centre) }) { return holding }
        return displays.max { overlap(window.frame, $0) < overlap(window.frame, $1) }
            .flatMap { overlap(window.frame, $0) > 0 ? $0 : nil }
    }

    /// The windows whose centre is on `display`, front to back.
    func windows(on display: CGRect) -> [Window] {
        windows.filter { display.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }

    /// The apps with a window open, each once, front first.
    var apps: [Window] {
        var seen = Set<String>()
        return windows.filter { seen.insert($0.appName).inserted }
    }

    /// Every app a request may name, each once: those with a window on
    /// screen, front first, then the parked ones — a parked window is in
    /// the Dock, off the window list, and "bring back Slack" names it.
    var appNames: [String] {
        var seen = Set<String>()
        return (apps.map(\.appName) + parked.map(\.appName)).filter { seen.insert($0).inserted }
    }

    private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }
}

extension WorldSnapshot.Parked {
    /// A window on the shelf, as a request sees it: its app and ticket.
    @MainActor init(_ parked: ParkedShelf.Parked) {
        self.init(ticket: parked.ticket, appName: parked.appName)
    }
}
