#if !APPSTORE
import AppKit
import ApplicationServices

/// Another app's selection: read it, find where it is, replace it, or copy
/// and paste through a borrowed clipboard where Accessibility can't reach.
///
/// Direct build only: a sandboxed app cannot use Accessibility on another
/// app (`AccessibilityBridge`, `WindowContextCapture` make the same split).
/// Every call waits at most `AccessibilityBridge.messagingTimeout` for the
/// other app.
@MainActor
enum SelectionBridge {

    /// The element with keyboard focus in `app`. Electron apps build their
    /// accessibility tree only when asked: `AXManualAccessibility` asks, and
    /// every other app ignores it.
    static func focusedElement(of app: NSRunningApplication) -> AXUIElement? {
        guard AccessibilityBridge.isTrusted else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, AccessibilityBridge.messagingTimeout)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let element = ref as! AXUIElement
        AXUIElementSetMessagingTimeout(element, AccessibilityBridge.messagingTimeout)
        return element
    }

    /// Nil when the element can't say; "" when nothing is selected.
    static func selectedText(_ element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &ref) == .success else {
            return nil
        }
        return (ref as? String) ?? ""
    }

    /// Whether the element holds text a ⌘C would copy as text. Finder's file
    /// list or the desktop would copy files: their selection is never copied.
    static func isTextLike(_ element: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &ref) == .success,
              let role = ref as? String else { return false }
        return ["AXTextArea", "AXTextField", "AXComboBox", "AXWebArea", "AXSearchField"].contains(role)
    }

    /// A password field: never read.
    static func isSecure(_ element: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &ref) == .success else { return false }
        return (ref as? String) == (kAXSecureTextFieldSubrole as String)
    }

    /// The selection's rect, in AppKit's y-up space. Nil when the app can't say.
    static func selectionBounds(_ element: AXUIElement) -> CGRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else { return nil }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         rangeRef, &boundsRef) == .success,
              let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect), rect.width > 0 || rect.height > 0 else { return nil }
        return DesktopSpace.current.flipped(rect)
    }

    /// Replaces the selection, but only if it is still the text Luna read:
    /// the user may have clicked elsewhere while the card was open.
    static func replaceSelection(_ element: AXUIElement, with replacement: String, expecting original: String) -> Bool {
        guard selectedText(element) == original else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFString) == .success
    }

    /// Types `text` at the caret, the way dictation lands.
    static func insertAtCaret(_ element: AXUIElement, _ text: String) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    // MARK: - The clipboard, borrowed

    /// Copies the selection with ⌘C and reads it, then gives the clipboard
    /// back. Nil when nothing came, or when what came is private (a password
    /// manager's concealed copy). A ⌘C the app handles late is still undone.
    static func copySelection(neverRead: [String] = [], board: NSPasteboard = .general) async -> String? {
        guard AccessibilityBridge.isTrusted else { return nil }
        let saved = ClipboardGuard.snapshot(board)
        let before = board.changeCount
        postCommand(key: 8)   // C
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(20))
            guard board.changeCount != before else { continue }
            let copied = ClipboardGuard.readableText(board, neverRead: neverRead)
            ClipboardGuard.restore(saved, to: board)
            return copied
        }
        // Nothing within a second: a busy app may still copy. Watch a while
        // longer, and put the user's clipboard back if it does.
        Task {
            for _ in 0..<75 {
                try? await Task.sleep(for: .milliseconds(20))
                if board.changeCount != before { ClipboardGuard.restore(saved, to: board); return }
            }
        }
        return nil
    }

    /// Brings `app` forward when a Luna panel holds the keyboard or another app
    /// is in front, and says whether it is in front now. A ⌘V never goes to an
    /// app that didn't come forward.
    static func focus(_ app: NSRunningApplication) async -> Bool {
        guard app.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }
        if NSApp.keyWindow != nil || NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(20))
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, NSApp.keyWindow == nil {
                    break
                }
            }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    /// Pastes `text` with ⌘V into `app` (the app in front by default), then
    /// gives the clipboard back — only once the app has read the text, so the
    /// old clipboard is never what lands. False, and nothing posted, when the
    /// app can't be brought forward.
    @discardableResult
    static func paste(_ text: String, into app: NSRunningApplication? = nil, board: NSPasteboard = .general) async -> Bool {
        guard AccessibilityBridge.isTrusted, let target = app ?? NSWorkspace.shared.frontmostApplication,
              await focus(target) else { return false }
        let saved = ClipboardGuard.snapshot(board)
        let provider = PasteProvider(text: text)
        board.clearContents()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        item.setData(Data(), forType: NSPasteboard.PasteboardType(ClipboardGuard.transient))
        item.setData(Data(), forType: NSPasteboard.PasteboardType(ClipboardGuard.autoGenerated))
        board.writeObjects([item])
        let ours = board.changeCount
        postCommand(key: 9)   // V
        for _ in 0..<100 where !provider.wasRead {
            try? await Task.sleep(for: .milliseconds(20))
        }
        // A little longer for the app to finish with it, then the user's clipboard back —
        // unless someone else has written to it meanwhile.
        try? await Task.sleep(for: .milliseconds(150))
        if board.changeCount == ours { ClipboardGuard.restore(saved, to: board) }
        return provider.wasRead
    }

    /// ⌘ plus a virtual key, to the app in front.
    private static func postCommand(key: CGKeyCode) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// Hands the text over only when the app asks for it: that's how Luna knows
/// the paste happened before it gives the clipboard back.
private final class PasteProvider: NSObject, NSPasteboardItemDataProvider {
    let text: String
    private(set) var wasRead = false

    init(text: String) { self.text = text }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        item.setString(text, forType: type)
        wasRead = true
    }
}
#endif
