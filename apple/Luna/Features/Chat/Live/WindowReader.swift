import AppKit
import ApplicationServices

/// Reads a window's text for the chat, only when the user asked: Chat opened
/// on the window, or the buddy dropped on it (`WindowContextCapture` is the
/// one caller). The selection when there is one, else the window's text off
/// its element tree (`TextTreeWalker`, which never reads a password field).
///
/// Refused for Luna's own windows, Writing's never-read apps and a focused
/// password field. Direct build only: a sandboxed app cannot read another
/// app through Accessibility. The decisions are pure and in both builds.
enum WindowReader {

    enum Refusal: Error, Equatable, Sendable {
        case lunasOwn
        /// An app in Settings → Writing's never-read list, by name.
        case neverRead(String)
        case notTrusted
        case secureField
        case nothingToRead

        /// The quiet line the chat shows under its chip, and what the
        /// readWindow tool answers.
        var note: String {
            switch self {
            case .lunasOwn:           "Luna doesn't read its own windows."
            case .neverRead(let app): "Luna doesn't read \(app)."
            case .notTrusted:         "Luna needs Accessibility to read this window."
            case .secureField:        "Luna doesn't read password fields."
            case .nothingToRead:      "There's no text Luna can read in this window."
            }
        }
    }

    /// Why a read must not happen, most specific first; nil when it may.
    /// A whole-window read past a focused password field goes ahead: the
    /// walker never reads the field.
    nonisolated static func refusal(bundleId: String?, appName: String, neverRead: [String], trusted: Bool,
                                    focusedIsSecure: Bool, wantsSelection: Bool) -> Refusal? {
        if let bundleId, bundleId == Bundle.main.bundleIdentifier { return .lunasOwn }
        if let bundleId, neverRead.contains(bundleId) { return .neverRead(appName) }
        if !trusted { return .notTrusted }
        if focusedIsSecure && wantsSelection { return .secureField }
        return nil
    }

    /// Whether the app's focused element is in the window being read, so its
    /// selection — and its password check — are that window's. Read by its
    /// frame (the buddy dropped on it), only when the focused element's own
    /// window is the one matched; else the focused window is the one read.
    nonisolated static func focusCounts(byFrame: Bool, focusIsIn focusWindow: AnyObject?, reading window: AnyObject?,
                                        same: (AnyObject, AnyObject) -> Bool) -> Bool {
        guard byFrame else { return true }
        guard let focusWindow, let window else { return false }
        return same(focusWindow, window)
    }

    /// What the text is, as the chip names it.
    nonisolated static func kind(bundleId: String?, rootRole: String?, hasSelection: Bool) -> WindowText.Kind {
        if hasSelection { return .selection }
        if let bundleId, WindowContextCapture.browserIDs.contains(bundleId) { return .page }
        if rootRole == webArea { return .page }
        if let bundleId, isCodeEditor(bundleId) { return .code }
        return .document
    }

    static let webArea = "AXWebArea"

    /// Xcode, VS Code (and VSCodium), Cursor, Zed, Nova, Sublime Text; every
    /// JetBrains IDE shares one prefix.
    static let codeEditors: Set<String> = [
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "dev.zed.Zed-Preview", "com.panic.Nova",
        "com.sublimetext.4", "com.sublimetext.3",
    ]

    nonisolated static func isCodeEditor(_ bundleId: String) -> Bool {
        codeEditors.contains(bundleId) || bundleId.hasPrefix("com.jetbrains.")
    }

    /// The text of `target`'s window: the one at `frame` (y-down, the window
    /// list's) when one was given, as the buddy's drop names it, else the
    /// app's focused one. Read on `WindowContextCapture`'s queue, since every
    /// AX call waits for the other app. Nothing in the test host.
    static func read(_ target: WindowContextCapture.Target, window frame: CGRect?, neverRead: [String],
                     selectionOnly: Bool = false) async -> Result<WindowText, Refusal> {
        guard !HookServer.isTestHost else { return .failure(.nothingToRead) }
        #if APPSTORE
        return .failure(.nothingToRead)
        #else
        return await withCheckedContinuation { continuation in
            WindowContextCapture.queue.async {
                continuation.resume(returning: readNow(target, frame: frame, neverRead: neverRead, selectionOnly: selectionOnly))
            }
        }
        #endif
    }

    #if !APPSTORE
    private static func readNow(_ target: WindowContextCapture.Target, frame: CGRect?, neverRead: [String],
                                selectionOnly: Bool) -> Result<WindowText, Refusal> {
        // Luna's own, the never-read apps and no permission are refused
        // before a single call reaches the app.
        let trusted = AccessibilityBridge.isTrusted
        if let refused = refusal(bundleId: target.bundleId, appName: target.name, neverRead: neverRead,
                                 trusted: trusted, focusedIsSecure: false, wantsSelection: false) {
            return .failure(refused)
        }
        // The dropped-on window by its frame, not the app's focused one,
        // which is the wrong one as soon as there are two.
        let window = frame.map { AccessibilityBridge.window(ofPID: target.pid, matching: $0) }
            ?? AccessibilityBridge.focusedWindow(ofPID: target.pid)
        // The focused element only when it is in that window: a selection
        // in another of the app's windows is not what the buddy was dropped on.
        let focused = focusedElement(ofPID: target.pid).flatMap { element in
            focusCounts(byFrame: frame != nil, focusIsIn: windowOf(element), reading: window,
                        same: { CFEqual($0 as CFTypeRef, $1 as CFTypeRef) }) ? element : nil
        }
        let secure = focused.map(isSecure) ?? false
        if let refused = refusal(bundleId: target.bundleId, appName: target.name, neverRead: neverRead,
                                 trusted: trusted, focusedIsSecure: secure, wantsSelection: selectionOnly) {
            return .failure(refused)
        }
        let limits = TextTreeWalker.Limits()

        // The selection, when the focused element holds one.
        if !secure, let focused, let selected = selectedText(focused)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selected.isEmpty {
            let cut = selected.count > limits.characters
            return .success(WindowText(appName: target.name, bundleId: target.bundleId, kind: .selection,
                                       text: cut ? String(selected.prefix(limits.characters)) : selected, cut: cut))
        }
        guard !selectionOnly else { return .failure(.nothingToRead) }

        // Else the window's text.
        guard let window else { return .failure(.nothingToRead) }
        let root = AXTextNode(window, seen: AXTextNode.Seen())
        let (text, cut) = TextTreeWalker.collect(root, limits: limits)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.nothingToRead) }
        let rootRole = root.seen.webArea ? webArea : root.role
        return .success(WindowText(appName: target.name, bundleId: target.bundleId,
                                   kind: kind(bundleId: target.bundleId, rootRole: rootRole, hasSelection: false),
                                   text: text, cut: cut))
    }

    /// The element with keyboard focus in the app; Electron apps build their
    /// tree only when asked (`AXManualAccessibility`, as `SelectionBridge`).
    private static func focusedElement(ofPID pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AccessibilityBridge.limitWaits(on: app)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let element = ref as! AXUIElement
        AccessibilityBridge.limitWaits(on: element)
        return element
    }

    /// The window an element is in.
    private static func windowOf(_ element: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    /// A password field by role or by subrole: apps draw them both ways.
    private static func isSecure(_ element: AXUIElement) -> Bool {
        AXTextNode.string(element, kAXRoleAttribute) == TextTreeWalker.secure
            || AXTextNode.string(element, kAXSubroleAttribute) == TextTreeWalker.secure
    }

    private static func selectedText(_ element: AXUIElement) -> String? {
        AXTextNode.string(element, kAXSelectedTextAttribute)
    }
    #endif
}

#if !APPSTORE
/// An AX element as the walker reads it. A class holding its element, never
/// a struct in a collection (CLAUDE.md, Snapping), with its children read
/// only when the walk reaches them, so a limit stops the AX calls too.
final class AXTextNode: TextNode {

    /// What the walk met on the way: a web area makes the text a page's.
    final class Seen { var webArea = false }

    private let element: AXUIElement
    let seen: Seen

    init(_ element: AXUIElement, seen: Seen) {
        AccessibilityBridge.limitWaits(on: element)
        self.element = element
        self.seen = seen
    }

    /// Read when the walk asks, once: a sibling past the node limit costs
    /// no call.
    lazy var role: String = {
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        if role == WindowReader.webArea { seen.webArea = true }
        return role
    }()

    var subrole: String? { Self.string(element, kAXSubroleAttribute) }

    /// Its value, else a title (a link's or a heading's words).
    var text: String? { Self.string(element, kAXValueAttribute) ?? Self.string(element, kAXTitleAttribute) }

    var children: [AXTextNode] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
              let elements = ref as? [AXUIElement] else { return [] }
        return elements.map { AXTextNode($0, seen: seen) }
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }
}
#endif
