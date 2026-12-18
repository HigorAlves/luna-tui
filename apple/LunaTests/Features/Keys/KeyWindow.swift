import SwiftUI
import Testing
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

    /// Until it is so. A second later the test fails: what it waits for did not come.
    func settle(_ what: String = "", _ done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        if !done() { Issue.record("settle timed out \(what)", sourceLocation: sourceLocation) }
    }

    /// Until SwiftUI has given the window's keys to the root's view.
    func focused(sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<100 where !(window.firstResponder is KeyCatcherView) { try? await Task.sleep(for: .milliseconds(10)) }
        if !(window.firstResponder is KeyCatcherView) {
            Issue.record("the root never had the keys: \(String(describing: window.firstResponder))", sourceLocation: sourceLocation)
        }
    }

    /// Until SwiftUI has let go of the first responder: the window's own view, a field's editor or a view of the test has the keys.
    func held(sourceLocation: SourceLocation = #_sourceLocation) async {
        func swiftUIs() -> Bool { KeyRoot.isSwiftUIs(window.firstResponder) && !(window.firstResponder is NSTextView) }
        for _ in 0..<100 where swiftUIs() { try? await Task.sleep(for: .milliseconds(10)) }
        if swiftUIs() {
            Issue.record("SwiftUI never let go of the keys: \(String(describing: window.firstResponder))", sourceLocation: sourceLocation)
        }
    }

    /// One turn of the main queue: what it holds for "now" has run.
    func turn() async {
        await withCheckedContinuation { c in DispatchQueue.main.asyncAfter(deadline: .now()) { c.resume() } }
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
        host.layoutSubtreeIfNeeded()
        // What the key queued on the main queue (a binding written, a focus moved) runs before the next key.
        await turn()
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

    private static func labels(_ object: NSObject) -> [String] {
        func read(_ key: String) -> Any? { object.responds(to: Selector((key))) ? object.value(forKey: key) : nil }
        return ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { read($0) as? String }.filter { !$0.isEmpty }
    }

    private static func children(_ object: NSObject) -> [Any] {
        let key = "accessibilityChildren"
        return (object.responds(to: Selector((key))) ? object.value(forKey: key) as? [Any] : nil) ?? []
    }

    private static func words(_ element: Any, _ depth: Int) -> [String] {
        guard depth < 40, let object = element as? NSObject else { return [] }
        return labels(object) + children(object).flatMap { words($0, depth + 1) }
    }

    /// Presses an element as VoiceOver's user would. SwiftUI's elements answer the press without saying
    /// they conform to the protocol, so it is called through the runtime.
    static func press(_ element: NSObject) -> Bool {
        let press = NSSelectorFromString("accessibilityPerformPress")
        guard element.responds(to: press) else { return false }
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(element.method(for: press), to: Press.self)(element, press)
    }

    /// Where an element is, on the screen.
    static func frame(_ element: NSObject) -> CGRect? { (element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue }

    /// The first element, in the tree's order, with a label, title or value `matches`.
    static func element(in view: NSView, where matches: (String) -> Bool) -> NSObject? { find(view, 0, matches) }

    private static func find(_ element: Any, _ depth: Int, _ matches: (String) -> Bool) -> NSObject? {
        guard depth < 40, let object = element as? NSObject else { return nil }
        if labels(object).contains(where: matches) { return object }
        for child in children(object) { if let found = find(child, depth + 1, matches) { return found } }
        return nil
    }
}
