#if !APPSTORE
import AppKit
import ApplicationServices

/// One app's windows, followed as they move, resize, open or close.
///
/// The only thing snapping leaves running between two of the user's moves,
/// so it is made only for an app that needs following — two linked windows,
/// an app with a rule — and gone the moment it does not: `invalidate()`, or
/// dropping the last reference, takes its notifications back and its source
/// off the run loop.
///
/// A `final class`, held in an array or as a property, never in a struct kept
/// in a Dictionary: it wraps an `AXObserver`, an opaque C pointer, and an
/// optional-chained read of a missing key there returns garbage (CLAUDE.md,
/// Snapping).
@MainActor
final class AXWindowObserver {

    /// The element the notification is about — a window, for the window
    /// notifications — and the notification's name.
    typealias Callback = @MainActor (_ element: AXUIElement, _ notification: String) -> Void

    let pid: pid_t
    /// What it was asked to follow, e.g. `kAXWindowMovedNotification`.
    let notifications: Set<String>
    /// What the app accepted. An app that does not answer, or a Luna without
    /// the permission, accepts nothing, and the observer stays quiet.
    private(set) var registered: Set<String> = []

    private var observer: AXObserver?
    private let app: AXUIElement
    private let callback: Callback
    /// Sets the bridge's messaging timeout on an element it delivers.
    private let limit: @MainActor (AXUIElement) -> Void

    /// Nil when macOS will not make an observer for `pid`.
    init?(pid: pid_t, notifications: Set<String>,
          limit: @escaping @MainActor (AXUIElement) -> Void = { AccessibilityBridge.limitWaits(on: $0) },
          callback: @escaping Callback) {
        var made: AXObserver?
        let created = AXObserverCreate(pid, { _, element, name, refcon in
            guard let refcon else { return }
            let observer = Unmanaged<AXWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
            let name = name as String
            // The source is on the main run loop: AX calls back on the main thread.
            MainActor.assumeIsolated { observer.receive(element, name) }
        }, &made)
        guard created == .success, let made else { return nil }

        self.pid = pid
        self.notifications = notifications
        self.callback = callback
        self.limit = limit
        observer = made
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AccessibilityBridge.messagingTimeout)

        // On the application element, which reports for all its windows,
        // created ones included.
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in notifications where AXObserverAddNotification(made, app, name as CFString, refcon) == .success {
            registered.insert(name)
        }
        // Common modes, so a move still arrives while one of Luna's own menus tracks.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
    }

    isolated deinit {
        invalidate()
    }

    var isObserving: Bool { observer != nil }

    /// The run loop source while it observes; for tests.
    var runLoopSource: CFRunLoopSource? {
        observer.map { AXObserverGetRunLoopSource($0) }
    }

    /// A notification heard from one window itself, not its app: a
    /// `final class` in an array, since it holds the element (CLAUDE.md,
    /// Snapping).
    private final class OnWindow {
        let element: AXUIElement
        let name: String
        init(element: AXUIElement, name: String) {
            self.element = element
            self.name = name
        }
    }
    private var onWindows: [OnWindow] = []

    /// Starts hearing `name` from `element` itself — what a window says only
    /// of itself, that it closed. False when it will not, or once invalidated.
    @discardableResult
    func add(_ name: String, on element: AXUIElement) -> Bool {
        guard let observer else { return false }
        if onWindows.contains(where: { $0.name == name && CFEqual($0.element, element) }) { return true }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(observer, element, name as CFString, refcon) == .success else { return false }
        onWindows.append(OnWindow(element: element, name: name))
        return true
    }

    /// Stops hearing `name` from `element`.
    func remove(_ name: String, on element: AXUIElement) {
        guard let observer, let i = onWindows.firstIndex(where: { $0.name == name && CFEqual($0.element, element) }) else { return }
        AXObserverRemoveNotification(observer, element, name as CFString)
        onWindows.remove(at: i)
    }

    /// Stops for good: the notifications go back and the source comes off the
    /// run loop. Safe to call twice.
    func invalidate() {
        guard let observer else { return }
        for name in registered {
            AXObserverRemoveNotification(observer, app, name as CFString)
        }
        registered = []
        for window in onWindows {
            AXObserverRemoveNotification(observer, window.element, window.name as CFString)
        }
        onWindows = []
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
    }

    /// One notification, on the main actor. Nothing once invalidated: a
    /// callback already queued when it stopped is dropped. The element comes
    /// with the system's wait, seconds long: the bridge's goes on it first,
    /// before anything reads it (a timeout belongs to the element it is set on).
    func receive(_ element: AXUIElement, _ notification: String) {
        guard observer != nil else { return }
        limit(element)
        callback(element, notification)
    }
}
#endif
