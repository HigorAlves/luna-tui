import AppKit
import ApplicationServices

/// Something that stops following when told: an app's Accessibility
/// observer, the workspace's notifications.
@MainActor
protocol WatchToken: AnyObject {
    /// Stops for good. Safe to call twice.
    func invalidate()
}

/// An app's observer, which can also hear what a window says only of
/// itself: that it closed (`kAXUIElementDestroyedNotification` comes from
/// the window, never from its app's element).
@MainActor
protocol WindowObservation: WatchToken {
    /// Starts hearing `notification` from `window` itself; false when it
    /// will not say it.
    func observe(_ notification: String, of window: AnyObject) -> Bool
    /// Stops; the observer going stops it too.
    func stopObserving(_ notification: String, of window: AnyObject)
}

/// An app as the workspace lists it: who it is, never what it shows.
struct RunningApp: Equatable, Sendable {
    var pid: pid_t
    var bundleId: String?
}

/// What the controllers that follow other apps' windows — linked edges, app
/// rules — need of Accessibility and the workspace. Behind a protocol so a
/// test drives them with made-up windows (`FakeWindowWatch`).
///
/// A window is handed out as an opaque object: an Accessibility element in
/// the app, anything in a test. Whoever keeps one keeps it in a `final
/// class` entry in an array, never a struct in a Dictionary (CLAUDE.md,
/// Snapping), and compares two with `isSame`.
@MainActor
protocol WindowWatch: AnyObject {
    /// Starts following `pid`'s windows for `notifications`, said with the
    /// window they are about; nil when macOS will not, or the app accepts
    /// none of them.
    func observe(pid: pid_t, notifications: Set<String>,
                 _ callback: @escaping @MainActor (AnyObject, String) -> Void) -> (any WindowObservation)?
    /// `pid`'s windows, front to back.
    func windows(ofPID pid: pid_t) -> [AnyObject]
    /// `pid`'s window at `frame`, y-down, within a point or two.
    func window(ofPID pid: pid_t, at frame: CGRect) -> AnyObject?
    /// Where a window is now, y-down; nil once it is gone.
    func frame(of window: AnyObject) -> CGRect?
    /// Moves a window and says where it landed; nil when it could not.
    func setFrame(_ frame: CGRect, of window: AnyObject) -> CGRect?
    /// Whether two windows handed out are the same window.
    func isSame(_ a: AnyObject, _ b: AnyObject) -> Bool
    /// Whether it is an ordinary window (`AXStandardWindow`), not a sheet,
    /// a panel or a dialog.
    func isStandardWindow(_ window: AnyObject) -> Bool
    /// The window server's number for `pid`'s window at `frame`: what a
    /// window is remembered by once it has moved.
    func number(ofPID pid: pid_t, at frame: CGRect) -> CGWindowID?
    /// The apps running now, Dock apps only.
    func runningApps() -> [RunningApp]
    /// Starts hearing apps launch, when asked, and quit.
    func observeApps(launched: (@MainActor (RunningApp) -> Void)?,
                     terminated: @escaping @MainActor (pid_t) -> Void) -> any WatchToken
}

#if !APPSTORE
extension AXWindowObserver: WindowObservation {
    func observe(_ notification: String, of window: AnyObject) -> Bool {
        guard let element = window as? LiveWindowWatch.Element else { return false }
        return add(notification, on: element.ax)
    }

    func stopObserving(_ notification: String, of window: AnyObject) {
        guard let element = window as? LiveWindowWatch.Element else { return }
        remove(notification, on: element.ax)
    }
}

/// The real thing: Accessibility for windows, NSWorkspace for apps.
@MainActor
final class LiveWindowWatch: WindowWatch {

    /// An Accessibility element, as the protocol hands windows out.
    final class Element {
        let ax: AXUIElement
        init(_ ax: AXUIElement) { self.ax = ax }
    }

    func observe(pid: pid_t, notifications: Set<String>,
                 _ callback: @escaping @MainActor (AnyObject, String) -> Void) -> (any WindowObservation)? {
        guard let observer = AXWindowObserver(pid: pid, notifications: notifications, callback: { element, name in
            callback(Element(element), name)
        }) else { return nil }
        // An app that took none of them would only hold a run loop source.
        guard !observer.registered.isEmpty else {
            observer.invalidate()
            return nil
        }
        return observer
    }

    func windows(ofPID pid: pid_t) -> [AnyObject] {
        AccessibilityBridge.windows(ofPID: pid).map(Element.init)
    }

    func window(ofPID pid: pid_t, at frame: CGRect) -> AnyObject? {
        AccessibilityBridge.window(ofPID: pid, matching: frame).map(Element.init)
    }

    func frame(of window: AnyObject) -> CGRect? {
        (window as? Element).flatMap { AccessibilityBridge.frame(of: $0.ax) }
    }

    func setFrame(_ frame: CGRect, of window: AnyObject) -> CGRect? {
        guard AccessibilityBridge.isTrusted, let element = window as? Element else { return nil }
        // Refused or not, where it ended up is what the link goes on from.
        _ = AccessibilityBridge.setFrame(frame, of: element.ax)
        return AccessibilityBridge.frame(of: element.ax)
    }

    func isSame(_ a: AnyObject, _ b: AnyObject) -> Bool {
        guard let a = a as? Element, let b = b as? Element else { return false }
        return CFEqual(a.ax, b.ax)
    }

    func isStandardWindow(_ window: AnyObject) -> Bool {
        (window as? Element).map { AccessibilityBridge.subrole(of: $0.ax) == kAXStandardWindowSubrole } ?? false
    }

    func number(ofPID pid: pid_t, at frame: CGRect) -> CGWindowID? {
        WindowLookup.live.number(ofPID: pid, at: frame)
    }

    func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { RunningApp(pid: $0.processIdentifier, bundleId: $0.bundleIdentifier) }
    }

    func observeApps(launched: (@MainActor (RunningApp) -> Void)?,
                     terminated: @escaping @MainActor (pid_t) -> Void) -> any WatchToken {
        WorkspaceApps(launched: launched, terminated: terminated)
    }
}

/// The workspace's word that an app launched, quit or came to the front,
/// while someone listens.
@MainActor
final class WorkspaceApps: WatchToken {
    private var observers: [NSObjectProtocol] = []

    init(launched: (@MainActor (RunningApp) -> Void)?, terminated: @escaping @MainActor (pid_t) -> Void,
         activated: (@MainActor (pid_t) -> Void)? = nil) {
        let center = NSWorkspace.shared.notificationCenter
        if let activated {
            observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                object: nil, queue: .main) { note in
                guard let app = Self.app(note) else { return }
                MainActor.assumeIsolated { activated(app.pid) }
            })
        }
        if let launched {
            observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                                object: nil, queue: .main) { note in
                guard let app = Self.app(note) else { return }
                MainActor.assumeIsolated { launched(app) }
            })
        }
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                            object: nil, queue: .main) { note in
            guard let app = Self.app(note) else { return }
            MainActor.assumeIsolated { terminated(app.pid) }
        })
    }

    private nonisolated static func app(_ note: Notification) -> RunningApp? {
        (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            .map { RunningApp(pid: $0.processIdentifier, bundleId: $0.bundleIdentifier) }
    }

    isolated deinit {
        invalidate()
    }

    func invalidate() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }
}
#endif
