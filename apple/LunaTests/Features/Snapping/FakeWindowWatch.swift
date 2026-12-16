import AppKit
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Windows, apps and their notifications, made up: what `WindowWatch` asks
/// of Accessibility and the workspace, so the controllers that follow
/// windows run in a test without either.
@MainActor
final class FakeWindowWatch: WindowWatch {

    /// A window: its app and where it is. Identity is the object's.
    final class Window {
        let pid: pid_t
        var frame: CGRect
        /// The window server's number for it.
        let number: CGWindowID
        /// Frames it reports next, one a read, before it settles on `frame`:
        /// a window still opening.
        var opening: [CGRect] = []
        /// False once closed: its frame no longer reads.
        var open = true
        /// False for a sheet, a panel, a dialog: `AXStandardWindow` or not.
        var standard = true
        init(pid: pid_t, frame: CGRect, number: CGWindowID) {
            self.pid = pid
            self.frame = frame
            self.number = number
        }
    }

    final class Token: WindowObservation {
        let pid: pid_t?
        let notifications: Set<String>
        let callback: (@MainActor (AnyObject, String) -> Void)?
        private(set) var invalidated = false
        /// What each window was asked to say of itself, as macOS needs for
        /// a window closing: the app's element does not say that.
        private(set) var watched: [(window: AnyObject, notification: String)] = []
        init(pid: pid_t?, notifications: Set<String>, callback: (@MainActor (AnyObject, String) -> Void)?) {
            self.pid = pid
            self.notifications = notifications
            self.callback = callback
        }
        func invalidate() {
            invalidated = true
            watched = []
        }
        func observe(_ notification: String, of window: AnyObject) -> Bool {
            guard !invalidated, (window as? Window)?.open == true else { return false }
            watched.append((window, notification))
            return true
        }
        func stopObserving(_ notification: String, of window: AnyObject) {
            watched.removeAll { $0.window === window && $0.notification == notification }
        }
        func watches(_ window: AnyObject, _ notification: String) -> Bool {
            watched.contains { $0.window === window && $0.notification == notification }
        }
    }

    var windows: [Window] = []
    /// Every observer made, live or not.
    private(set) var tokens: [Token] = []
    /// Every frame set, in order.
    private(set) var sets: [(window: Window, frame: CGRect)] = []
    /// Pids macOS will not make an observer for.
    var refuses: Set<pid_t> = []
    /// Pids macOS will not make one for this many times more: an app still
    /// launching, whose Accessibility is not up yet.
    var refusesFor: [pid_t: Int] = [:]
    /// How many times an observer was asked for, by pid.
    private(set) var asked: [pid_t: Int] = [:]

    /// The apps running, front to back as the workspace lists them.
    var running: [RunningApp] = []

    private var appTokens: [(token: Token, launched: (@MainActor (RunningApp) -> Void)?,
                             terminated: @MainActor (pid_t) -> Void)] = []
    private var numbers: CGWindowID = 0

    @discardableResult
    func add(pid: pid_t, _ frame: CGRect) -> Window {
        numbers += 1
        let w = Window(pid: pid, frame: frame, number: numbers)
        windows.append(w)
        return w
    }

    // MARK: - WindowWatch

    func observe(pid: pid_t, notifications: Set<String>,
                 _ callback: @escaping @MainActor (AnyObject, String) -> Void) -> (any WindowObservation)? {
        asked[pid, default: 0] += 1
        guard !refuses.contains(pid) else { return nil }
        if let left = refusesFor[pid], left > 0 {
            refusesFor[pid] = left - 1
            return nil
        }
        let token = Token(pid: pid, notifications: notifications, callback: callback)
        tokens.append(token)
        return token
    }

    func window(ofPID pid: pid_t, at frame: CGRect) -> AnyObject? {
        windows.first { $0.open && $0.pid == pid && SnapCycle.isClose($0.frame, frame) }
    }

    func windows(ofPID pid: pid_t) -> [AnyObject] {
        windows.filter { $0.open && $0.pid == pid }
    }

    /// Each read of a window still opening takes the next of its frames.
    private(set) var reads = 0

    func frame(of window: AnyObject) -> CGRect? {
        guard let w = window as? Window, w.open else { return nil }
        reads += 1
        if !w.opening.isEmpty { return w.opening.removeFirst() }
        return w.frame
    }

    func setFrame(_ frame: CGRect, of window: AnyObject) -> CGRect? {
        guard let w = window as? Window, w.open else { return nil }
        w.frame = frame
        sets.append((w, frame))
        return frame
    }

    func isSame(_ a: AnyObject, _ b: AnyObject) -> Bool { a === b }

    func isStandardWindow(_ window: AnyObject) -> Bool {
        (window as? Window)?.standard ?? false
    }

    func number(ofPID pid: pid_t, at frame: CGRect) -> CGWindowID? {
        windows.first { $0.open && $0.pid == pid && SnapCycle.isClose($0.frame, frame) }?.number
    }

    func runningApps() -> [RunningApp] { running }

    func observeApps(launched: (@MainActor (RunningApp) -> Void)?,
                     terminated: @escaping @MainActor (pid_t) -> Void) -> any WatchToken {
        let token = Token(pid: nil, notifications: [], callback: nil)
        tokens.append(token)
        appTokens.append((token, launched, terminated))
        return token
    }

    /// The workspace's own observers still listening.
    var appObservers: Int { appTokens.filter { !$0.token.invalidated }.count }

    // MARK: - Driving it

    /// The observers still listening for one app's windows.
    func live(_ pid: pid_t) -> [Token] { tokens.filter { $0.pid == pid && !$0.invalidated } }
    /// Every observer still listening, the workspace's included.
    var liveCount: Int { tokens.filter { !$0.invalidated }.count }

    /// Says `notification` about `window` to its app's observers.
    func say(_ notification: String, _ window: Window) {
        for token in live(window.pid) where token.notifications.contains(notification) {
            token.callback?(window, notification)
        }
    }

    /// The user moves or resizes a window: it goes there and says so.
    func user(_ window: Window, to frame: CGRect) {
        let resized = frame.size != window.frame.size
        window.frame = frame
        say(resized ? kAXWindowResizedNotification : kAXWindowMovedNotification, window)
    }

    /// Closes a window: only an observer it was asked to say so on hears it.
    func close(_ window: Window) {
        window.open = false
        for token in live(window.pid) where token.watches(window, kAXUIElementDestroyedNotification) {
            token.callback?(window, kAXUIElementDestroyedNotification)
        }
    }

    func quit(_ pid: pid_t) {
        windows.removeAll { $0.pid == pid }
        running.removeAll { $0.pid == pid }
        for app in appTokens where !app.token.invalidated { app.terminated(pid) }
    }

    func launch(_ app: RunningApp) {
        running.append(app)
        for listener in appTokens where !listener.token.invalidated { listener.launched?(app) }
    }

    /// A new window, said to its app's observers.
    @discardableResult
    func create(pid: pid_t, _ frame: CGRect) -> Window {
        let w = add(pid: pid, frame)
        say(kAXWindowCreatedNotification, w)
        return w
    }
}
