import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// A window far off the screen that believes it is key, and the real key
/// events sent through it: what a press does goes through AppKit, SwiftUI's
/// focus and the field editor, as on screen. Never the app's active window.
@MainActor
final class KeyWindow {
    private final class Window: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// Takes a click whether or not the app is the one in front: the test
    /// host is, or isn't, as its user happens to be doing something else.
    private final class Host: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(_ view: some View, width: CGFloat = 800, height: CGFloat = 600) {
        host = Host(rootView: AnyView(view.frame(width: width, height: height).lunaEnvironment()))
        window = Window(contentRect: NSRect(x: -9000, y: -9000, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderFrontRegardless()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    /// Until it is so, or a second has passed.
    func settle(_ done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// What SwiftUI has in flight, done.
    func rest(_ milliseconds: Int = 60) async {
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// A key down and up: "a", "A" (⇧), "ctrl+d", "enter", "keypad", "esc", "tab", "shift+tab", "up" …
    func press(_ keys: String..., repeating: Bool = false, capsLock: Bool = false, in other: NSWindow? = nil) async {
        for key in keys { await send(key, repeating: repeating, capsLock: capsLock, to: other ?? window) }
    }

    private func send(_ key: String, repeating: Bool, capsLock: Bool, to window: NSWindow) async {
        var flags: NSEvent.ModifierFlags = capsLock ? [.capsLock] : []
        var name = key
        for (word, flag) in [("ctrl+", NSEvent.ModifierFlags.control), ("shift+", .shift), ("cmd+", .command), ("alt+", .option)] where name.hasPrefix(word) && name.count > word.count {
            flags.insert(flag)
            name = String(name.dropFirst(word.count))
        }
        let named: [String: (String, UInt16)] = [
            "enter": ("\r", 36), "keypad": ("\u{3}", 76), "esc": ("\u{1B}", 53), "tab": ("\t", 48), "space": (" ", 49), "delete": ("\u{7F}", 51),
            "up": ("\u{F700}", 126), "down": ("\u{F701}", 125), "left": ("\u{F702}", 123), "right": ("\u{F703}", 124),
            "pageup": ("\u{F72C}", 116), "pagedown": ("\u{F72D}", 121),
        ]
        var (characters, code) = named[name] ?? (name, 0)
        var plain = characters
        if ["up", "down", "left", "right"].contains(name) { flags.formUnion([.numericPad, .function]) }
        if name == "keypad" { flags.insert(.numericPad) }
        if name == "tab", flags.contains(.shift) { characters = "\u{19}"; plain = "\u{19}" }
        if named[name] == nil, name.count == 1, let c = name.first {
            if c.isUppercase { flags.insert(.shift) }
            if capsLock { characters = name.uppercased() }
            if flags.contains(.control), let a = c.lowercased().first?.asciiValue, (97...122).contains(a) { characters = String(UnicodeScalar(a - 96)) }
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: plain,
                                               isARepeat: repeating && type == .keyDown, keyCode: code) else { continue }
            // NSApp hands a window that isn't truly key nothing, so what watches
            // its presses (the root's monitor) is told first, as NSApp would.
            if type == .keyDown, let root = window.contentView.flatMap(Self.catcher), root.typed(event) { break }
            window.sendEvent(event)
        }
        await rest()
    }

    private static func catcher(_ view: NSView) -> KeyCatcherView? {
        (view as? KeyCatcherView) ?? view.subviews.lazy.compactMap { catcher($0) }.first
    }

    func type(_ text: String) async {
        for c in text { await send(String(c), repeating: false, capsLock: false, to: window) }
    }

    /// The field editor in front, where a field has the cursor.
    var editor: NSTextView? { window.firstResponder as? NSTextView }

    func click(x: CGFloat, y: CGFloat, in other: NSWindow? = nil) async {
        let window = other ?? window
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            // Through the app, as a press comes: what watches presses hears it there.
            NSApp.sendEvent(event)
        }
        await rest()
    }
}

/// What VoiceOver would find in a view, in its order.
@MainActor
enum AXWords {
    static func of(_ view: NSView) -> [String] { words(view, 0) }

    /// SwiftUI builds its tree once something like VoiceOver is there to read it.
    static func on(_ on: Bool) {
        NSApp.accessibilitySetValue(on as NSNumber, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    private static func words(_ element: Any, _ depth: Int) -> [String] {
        guard depth < 40, let object = element as? NSObject else { return [] }
        func read(_ key: String) -> Any? { object.responds(to: Selector((key))) ? object.value(forKey: key) : nil }
        let own = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { read($0) as? String }.filter { !$0.isEmpty }
        return own + ((read("accessibilityChildren") as? [Any]) ?? []).flatMap { words($0, depth + 1) }
    }
}
