import AppKit
import LunaDesign
import ApplicationServices
import CoreGraphics

/// What parking needs of Accessibility and the workspace. Behind a protocol
/// so a test parks made-up windows; the live one is `LiveParkingBridge`.
///
/// A window is handed out as an opaque object, kept by the shelf in a
/// `final class` entry in an array, never a struct in a Dictionary
/// (CLAUDE.md, Snapping).
@MainActor
protocol ParkingBridge: AnyObject {
    /// The window a drag carried or a key caught, where it is now; nil when
    /// Accessibility cannot reach it.
    func window(for dragged: DraggedWindow) -> AnyObject?
    /// Whether the window sits in the Dock; nil once it no longer answers.
    func isMinimized(_ window: AnyObject) -> Bool?
    /// Sends it to the Dock, or brings it back; false when it would not go.
    func setMinimized(_ window: AnyObject, _ minimized: Bool) -> Bool
    /// Brings it in front, its app with it.
    func raise(_ window: AnyObject) -> Bool
    /// Moves it to `frame`, y-down; false when it would not go.
    func setFrame(_ frame: CGRect, of window: AnyObject) -> Bool
    /// Where it is now, y-down — for a window in the Dock, where it would
    /// come back; nil once it no longer answers.
    func frame(of window: AnyObject) -> CGRect?
    /// Every display's usable area, y-down, the main display's first.
    func usableAreas() -> [CGRect]
    /// The app behind `pid`: its bundle and its name, never a window's title.
    func app(ofPID pid: pid_t) -> (bundleId: String?, name: String)?
    /// Hears apps quit and come to the front, until the token is invalidated.
    func observeApps(terminated: @escaping @MainActor (pid_t) -> Void,
                     activated: @escaping @MainActor (pid_t) -> Void) -> any WatchToken
}

/// Windows parked in the notch: minimized, and remembered — where each was,
/// whose it is, when — until it is put back exactly there.
///
/// Memory only: a parked window is an Accessibility element and a frame for
/// as long as Luna runs, and nothing about it is written anywhere. Parking
/// opens nothing; the closed island's rung says how many there are
/// (`CompactRung.parked`), and `.parked` lists them.
///
/// Nothing runs while it waits: the workspace is listened to for apps
/// quitting and coming forward only while something is parked. A window
/// that has gone, or was taken back from the Dock by hand, is noticed when
/// an app comes forward — its own does as it leaves the Dock — or the shelf
/// is shown or used; never polled for.
@Observable
@MainActor
final class ParkedShelf {

    /// A parked window. Holds its Accessibility element, so a `final class`
    /// kept in an array (CLAUDE.md, Snapping).
    final class Parked: Identifiable {
        let element: AnyObject
        /// Where it was, y-down: where it goes back.
        let frame: CGRect
        /// The usable area of the display it was on, y-down: what its share
        /// is of, should that display be gone when it goes back.
        let display: CGRect?
        let pid: pid_t
        let bundleId: String?
        let appName: String
        let parkedAt: Date
        /// Its own number on this shelf, never given to another window: what
        /// a Luna Action names it by, from its preview to its undo, as its
        /// place moves when another window comes off the shelf.
        let ticket: Int

        init(element: AnyObject, frame: CGRect, display: CGRect? = nil, pid: pid_t, bundleId: String?,
             appName: String, parkedAt: Date, ticket: Int = 0) {
            self.element = element
            self.frame = frame
            self.display = display
            self.pid = pid
            self.bundleId = bundleId
            self.appName = appName
            self.parkedAt = parkedAt
            self.ticket = ticket
        }
    }

    /// What only the island can do, handed in by `IslandWindowController`.
    struct Island {
        /// Fold the island, if it still shows `.parked`.
        var close: @MainActor () -> Void
        /// Take the keys (`IslandWindowController.takeKeys`); returns the
        /// owner to give them back with.
        var takeKeys: @MainActor (_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool,
                                  _ lost: @escaping @MainActor () -> Void) -> Int
        /// Give the keys back, if this owner still has them.
        var releaseKeys: @MainActor (Int) -> Void
    }

    /// The parked windows, in the order they were parked: 1 is the first.
    private(set) var parked: [Parked] = [] {
        didSet { changes &+= 1 }
    }
    /// Counts every change to `parked`: a Luna Action's places on the shelf
    /// hold only while it has not moved on (`ActionRunner`).
    @ObservationIgnored private(set) var changes = 0
    /// The last ticket given out (`Parked.ticket`).
    @ObservationIgnored private var lastTicket = 0

    var count: Int { parked.count }

    /// Whether `.parked` is open and has the keys.
    var isShowing: Bool { keys != nil }

    @ObservationIgnored private let bridge: any ParkingBridge
    @ObservationIgnored private let island: Island
    @ObservationIgnored private let now: @MainActor () -> Date
    /// The keys' owner while `.parked` is open.
    private var keys: Int?
    /// The workspace, while something is parked.
    @ObservationIgnored private var workspace: (any WatchToken)?

    init(bridge: any ParkingBridge, island: Island, now: @escaping @MainActor () -> Date = { Date() }) {
        self.bridge = bridge
        self.island = island
        self.now = now
    }

    // MARK: - Parking

    /// Minimizes `window` and keeps it on the shelf; false, and nothing
    /// kept, when it cannot be reached or will not go.
    @discardableResult
    func park(_ window: DraggedWindow) -> Bool {
        guard let element = bridge.window(for: window), bridge.setMinimized(element, true) else { return false }
        let pid = pid_t(window.id)
        let app = bridge.app(ofPID: pid)
        let areas = bridge.usableAreas()
        let display = SnapController.display(holding: window.frame, among: areas).map { areas[$0] }
        lastTicket &+= 1
        parked.append(Parked(element: element, frame: window.frame, display: display, pid: pid,
                             bundleId: app?.bundleId, appName: app?.name ?? "", parkedAt: now(), ticket: lastTicket))
        followApps()
        return true
    }

    /// Brings parked window `index` back where it was, in front. Through the
    /// bridge on the element held, not `SnapController.apply`: a minimized
    /// window is not in the window server's list of what is on screen, where
    /// the apply path finds a window, and a put-back is not a move to undo.
    @discardableResult
    func putBack(_ index: Int) -> Bool {
        guard parked.indices.contains(index) else { return false }
        let entry = parked.remove(at: index)
        defer {
            followApps()
            if parked.isEmpty, isShowing { close() }
        }
        guard bridge.isMinimized(entry.element) != nil else { return false }
        // Read before it leaves the Dock: where macOS would bring it back.
        let target = Self.frame(for: entry, now: bridge.frame(of: entry.element), areas: bridge.usableAreas())
        _ = bridge.setMinimized(entry.element, false)
        _ = bridge.setFrame(target, of: entry.element)
        _ = bridge.raise(entry.element)
        return true
    }

    /// The parked window with this ticket back where it was, wherever it
    /// sits on the shelf now; false when it is no longer parked.
    @discardableResult
    func putBack(ticket: Int) -> Bool {
        guard let index = parked.firstIndex(where: { $0.ticket == ticket }) else { return false }
        return putBack(index)
    }

    /// Where a parked window goes back: where it was, while that is on a
    /// display still there. With its display gone, the same share of the
    /// display it is on now (`now`, where the Dock would bring it back) —
    /// else of the main display — never off every screen.
    nonisolated static func frame(for entry: Parked, now: CGRect?, areas: [CGRect]) -> CGRect {
        let centre = CGPoint(x: entry.frame.midX, y: entry.frame.midY)
        guard !areas.isEmpty, !areas.contains(where: { $0.contains(centre) }) else { return entry.frame }
        let to = now.flatMap { SnapController.display(holding: $0, among: areas) }.map { areas[$0] } ?? areas[0]
        guard let from = entry.display else {
            // Parked from off every screen: its size, in the middle of one.
            let size = CGSize(width: min(entry.frame.width, to.width), height: min(entry.frame.height, to.height))
            return CGRect(x: (to.midX - size.width / 2).rounded(), y: (to.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        }
        return DisplayMove.frame(entry.frame, from: from, to: to)
    }

    /// Every parked window back where it was, the first parked first.
    func putBackAll() {
        while !parked.isEmpty { putBack(0) }
    }

    /// Drops what is no longer parked: a window that does not answer, or one
    /// taken back from the Dock by hand.
    func prune() {
        let kept = parked.filter { bridge.isMinimized($0.element) == true }
        if kept.count != parked.count {
            parked = kept
            followApps()
        }
    }

    /// An app came to the front — as it does when one of its windows is
    /// taken back from the Dock by hand: what is no longer parked stops
    /// counting now, not when the shelf is next shown.
    private func appCameForward() {
        prune()
        if parked.isEmpty, isShowing { close() }
    }

    /// Listens for apps quitting and coming forward while something is
    /// parked, and only then.
    private func followApps() {
        if parked.isEmpty {
            workspace?.invalidate()
            workspace = nil
        } else if workspace == nil {
            workspace = bridge.observeApps(terminated: { [weak self] pid in self?.quit(pid) },
                                       activated: { [weak self] _ in self?.appCameForward() })
        }
    }

    private func quit(_ pid: pid_t) {
        parked.removeAll { $0.pid == pid }
        followApps()
        if parked.isEmpty, isShowing { close() }
    }

    // MARK: - The view

    /// What the island shows now. `.parked` opening takes the keys — after
    /// dropping what is gone, and closing at once if nothing is left —
    /// and anything else showing gives them back.
    func islandShows(_ view: IslandView, open: Bool) {
        guard view == .parked, open else {
            releaseKeys()
            return
        }
        guard keys == nil else { return }
        prune()
        guard !parked.isEmpty else {
            island.close()
            return
        }
        keys = island.takeKeys({ [weak self] code, modifiers in self?.handleKey(code, modifiers) ?? false },
                               { [weak self] in self?.close() })
    }

    /// A key while `.parked` is open: 1–9 put that window back, ⏎ the first,
    /// esc closes. Any other key is typing meant for another app, so the view
    /// closes rather than hold it; taken, not passed on, or the panel beeps.
    @discardableResult
    func handleKey(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard isShowing else { return false }
        if let digit = SnapKeys.Key.digits.firstIndex(of: code) {
            if parked.indices.contains(digit) { putBack(digit) }
            return true
        }
        switch code {
        case SnapKeys.Key.return, SnapKeys.Key.keypadEnter:
            if !parked.isEmpty { putBack(0) }
        default:
            close()
        }
        return true
    }

    /// Gives the keys back and folds the island.
    func close() {
        releaseKeys()
        island.close()
    }

    private func releaseKeys() {
        guard let keys else { return }
        self.keys = nil
        island.releaseKeys(keys)
    }
}

#if !APPSTORE
/// The real thing: Accessibility for the window, NSWorkspace for its app.
@MainActor
final class LiveParkingBridge: ParkingBridge {

    /// Where a window is now: a dragged one has moved since it was picked
    /// up, so the window server is asked by its number; a focused one is
    /// where its frame says.
    func window(for dragged: DraggedWindow) -> AnyObject? {
        let pid = pid_t(dragged.id)
        let now = dragged.windowID.flatMap { WindowLookup.live.bounds(of: $0) } ?? dragged.frame
        // A numbered window not found is not stood in for by the app's
        // focused one: that would minimize a window nobody asked to park.
        let window = SnapController.pick(at: now, focused: AccessibilityBridge.focusedWindow(ofPID: pid),
                                         windows: { AccessibilityBridge.windows(ofPID: pid) },
                                         frame: { AccessibilityBridge.frame(of: $0) },
                                         numbered: dragged.windowID != nil)
        return window.map(LiveWindowWatch.Element.init)
    }

    func isMinimized(_ window: AnyObject) -> Bool? {
        (window as? LiveWindowWatch.Element).flatMap { AccessibilityBridge.isMinimized($0.ax) }
    }

    func setMinimized(_ window: AnyObject, _ minimized: Bool) -> Bool {
        guard AccessibilityBridge.isTrusted, let element = window as? LiveWindowWatch.Element else { return false }
        return AccessibilityBridge.setMinimized(element.ax, minimized)
    }

    /// The window in front of its app's, and its app in front: a window put
    /// back is one to use.
    func raise(_ window: AnyObject) -> Bool {
        guard let element = window as? LiveWindowWatch.Element else { return false }
        var pid: pid_t = 0
        if AXUIElementGetPid(element.ax, &pid) == .success {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
        return AccessibilityBridge.raise(element.ax)
    }

    func setFrame(_ frame: CGRect, of window: AnyObject) -> Bool {
        guard let element = window as? LiveWindowWatch.Element else { return false }
        if case .success = AccessibilityBridge.setFrame(frame, of: element.ax) { return true }
        return false
    }

    func frame(of window: AnyObject) -> CGRect? {
        (window as? LiveWindowWatch.Element).flatMap { AccessibilityBridge.frame(of: $0.ax) }
    }

    /// `NSScreen.screens` lists the main display first.
    func usableAreas() -> [CGRect] {
        let desktop = DesktopSpace.current
        return NSScreen.screens.map { desktop.flipped($0.visibleFrame) }
    }

    func app(ofPID pid: pid_t) -> (bundleId: String?, name: String)? {
        NSRunningApplication(processIdentifier: pid).map { ($0.bundleIdentifier, $0.localizedName ?? "") }
    }

    func observeApps(terminated: @escaping @MainActor (pid_t) -> Void,
                     activated: @escaping @MainActor (pid_t) -> Void) -> any WatchToken {
        WorkspaceApps(launched: nil, terminated: terminated, activated: activated)
    }
}
#endif
