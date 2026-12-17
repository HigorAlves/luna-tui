#if !APPSTORE
import AppKit
import ApplicationServices
import CoreGraphics

/// The only code that touches another application's windows.
///
/// Confined to the direct build. `LunaAppStore` is sandboxed, and a sandboxed
/// app cannot drive another app through the Accessibility API —
/// `WindowContextCapture` already makes the same split. Magnet ships this on the
/// Mac App Store only because its build carries no sandbox entitlement at all,
/// which it is grandfathered into and a new submission is not.
enum AccessibilityBridge {

    enum Failure: Error, Equatable {
        case notTrusted
        case noFocusedWindow
        case unreadable
        /// The window accepted the call and stayed where it was. Some windows
        /// have a minimum size, and a few apps simply refuse.
        case refused(got: CGRect, wanted: CGRect)
    }

    /// How long a call waits for the other app to answer. Every call here is a
    /// synchronous round trip made from Luna's main thread, and the system
    /// default lets a hung app hold it for several seconds — per call, and a
    /// snap makes five. An app slower than this is reported as out of reach.
    static let messagingTimeout: Float = 0.25

    /// Puts `messagingTimeout` on an element the bridge did not make — one
    /// an observer delivers — before it is read.
    static func limitWaits(on element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
    }

    // MARK: - Permission

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Raises the system Accessibility prompt. Returns the trust state as it was
    /// *before* the prompt — macOS grants asynchronously and only takes effect
    /// after the app is relaunched or re-checked, so callers must not treat a
    /// `false` here as a refusal.
    @discardableResult
    static func requestTrust() -> Bool {
        // The literal rather than `kAXTrustedCheckOptionPrompt`: that symbol is
        // imported from C as a global `var`, which Swift 6 rejects as shared
        // mutable state. The key's value is API and will not change.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Reading

    /// The frontmost window of the frontmost application.
    static func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return focusedWindow(ofPID: app.processIdentifier)
    }

    static func focusedWindow(ofPID pid: pid_t) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, messagingTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let ref else { return nil }
        let window = ref as! AXUIElement
        // A timeout belongs to the element it was set on, not to the app behind
        // it: the window every later read and write goes through needs its own.
        AXUIElementSetMessagingTimeout(window, messagingTimeout)
        return window
    }

    /// The window's frame in the y-down space AX uses, which is also the space
    /// `WindowGrid` works in — so no flip is needed anywhere in this feature.
    static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = value(of: window, kAXPositionAttribute, .cgPoint, CGPoint.self),
              let size = value(of: window, kAXSizeAttribute, .cgSize, CGSize.self) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// The window's title, as its app reports it; nil when it has none.
    static func title(of window: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    // MARK: - An app's windows

    /// Every window the app reports, front to back, each with the timeout set
    /// on it like any element the bridge hands out. Empty for an app that does
    /// not answer, or without the permission.
    static func windows(ofPID pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, messagingTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
              let windows = ref as? [AXUIElement] else { return [] }
        for window in windows { AXUIElementSetMessagingTimeout(window, messagingTimeout) }
        return windows
    }

    /// The window of `pid` at `frame`, y-down: how a window found in the
    /// window server's list, or dragged, is reached when its app has several.
    /// The focused window is the wrong one as soon as there are two.
    static func window(ofPID pid: pid_t, matching frame: CGRect) -> AXUIElement? {
        let windows = windows(ofPID: pid)
        return index(matching: frame, in: windows.map { self.frame(of: $0) }).map { windows[$0] }
    }

    /// How far an app's own frame may sit from the listed one and still be
    /// that window: apps round the frames they are given and report.
    static let frameTolerance: CGFloat = 2

    /// The first of `frames` within `frameTolerance` of `target` on every
    /// edge, front to back as the app lists them; nil frames (windows that did
    /// not answer) are passed over.
    static func index(matching target: CGRect, in frames: [CGRect?]) -> Int? {
        frames.firstIndex { $0.map { isClose($0, target) } ?? false }
    }

    static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= frameTolerance && abs(a.minY - b.minY) <= frameTolerance
            && abs(a.width - b.width) <= frameTolerance && abs(a.height - b.height) <= frameTolerance
    }

    /// What kind of window it is — `AXStandardWindow`, `AXDialog`,
    /// `AXFloatingWindow` — never what it shows; nil when it does not answer.
    static func subrole(of window: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    /// Whether the window sits in the Dock; nil when it does not answer.
    static func isMinimized(_ window: AXUIElement) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &ref) == .success else { return nil }
        return ref as? Bool
    }

    private static func value<T>(of element: AXUIElement, _ attribute: String,
                                 _ type: AXValueType, _ as: T.Type) -> T? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success,
              let ref else { return nil }
        // swiftlint:disable:next force_cast
        let axValue = ref as! AXValue
        let out = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { out.deallocate() }
        guard AXValueGetValue(axValue, type, out) else { return nil }
        return out.pointee
    }

    // MARK: - Writing

    /// Moves and resizes a window.
    ///
    /// Size, then position, then size again. This is not superstition: a window
    /// at the right edge of the screen cannot grow until it has moved, and a
    /// window larger than the destination cannot move fully into place until it
    /// has shrunk — so a single pass lands short for roughly half the cases.
    /// Doing size first, then position, then size again settles both orders.
    @discardableResult
    static func setFrame(_ target: CGRect, of window: AXUIElement) -> Result<Void, Failure> {
        guard isTrusted else { return .failure(.notTrusted) }

        set(window, kAXSizeAttribute, .cgSize, target.size)
        set(window, kAXPositionAttribute, .cgPoint, target.origin)
        set(window, kAXSizeAttribute, .cgSize, target.size)

        guard let landed = frame(of: window) else { return .failure(.unreadable) }
        // A window with a minimum size lands close but not exact; 2pt of slack
        // keeps those out of the failure path while still catching a refusal.
        guard isClose(landed, target) else { return .failure(.refused(got: landed, wanted: target)) }
        return .success(())
    }

    /// Sends the window to the Dock, or brings it back. Parking a window is
    /// minimizing it: no app lets another take a window off screen otherwise.
    @discardableResult
    static func setMinimized(_ window: AXUIElement, _ minimized: Bool) -> Bool {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString,
                                     (minimized ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
    }

    /// Brings the window in front of its app's others.
    @discardableResult
    static func raise(_ window: AXUIElement) -> Bool {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }

    private static func set<T>(_ element: AXUIElement, _ attribute: String,
                               _ type: AXValueType, _ value: T) {
        guard let axValue = withUnsafePointer(to: value, { AXValueCreate(type, $0) }) else { return }
        AXUIElementSetAttributeValue(element, attribute as CFString, axValue)
    }
}
#endif
