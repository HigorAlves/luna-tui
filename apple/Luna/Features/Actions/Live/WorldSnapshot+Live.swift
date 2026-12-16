import CoreGraphics
import Foundation

extension WorldSnapshot {

    /// The desktop as it is now, taken once per request: the window server's
    /// list (owners and frames, as Fill the rest reads it), the displays'
    /// usable areas, the saved desks with what putting each back would move,
    /// the parked apps and the focus timer.
    ///
    /// The App Store build cannot read or move another app's windows: it
    /// knows only the displays and the timer, and says so for a window request.
    /// `snap` is the direct build's (the App Store build has none and ignores it).
    @MainActor static func live(engine: PomodoroEngine = .shared, snap: SnapService? = nil) -> WorldSnapshot {
        // A paused focus is one in progress: not started over, and stoppable.
        let focusRunning = engine.focusInProgress
        let displays = DesktopSpace.current.usableAreas
        #if APPSTORE
        return WorldSnapshot(windows: [], displays: displays, desks: [], focusRunning: focusRunning,
                             padding: 0, canMoveWindows: false, appStore: true)
        #else
        let snap = snap ?? .shared
        let listed = WindowLookup.live.onScreen()
        let desks = snap.desks?.desks ?? []
        var world = WorldSnapshot(candidates: listed, displays: displays, desks: desks,
                                  parked: snap.shelf?.parked.map(Parked.init) ?? [], focusRunning: focusRunning,
                                  padding: snap.padding, portraitThirds: snap.portraitThirds,
                                  canMoveWindows: snap.hasPermission, snappingOn: snap.isEnabled)
        // What each desk would move, on these windows, as its put-back plans it.
        let screens = DeskService.liveScreens()
        for desk in desks {
            guard let saved = snap.desks?.snapshot(of: desk.id) else { continue }
            world.deskMoves[desk.id] = DeskMatcher.plan(saved, running: listed, screens: screens).moves.compactMap { move in
                world.windows.first { $0.windowID == move.windowID }.map { PlannedMove(window: $0, to: move.target) }
            }
        }
        return world
        #endif
    }
}
