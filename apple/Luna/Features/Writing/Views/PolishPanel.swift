import AppKit
import SwiftUI

/// A key the polish card answers.
enum PolishKey: Equatable {
    case replace, pasteHere, copy, close
    case up, down, toggle
    case switchMode
    /// 0…5: Rewrite's tones, in `Tone.allCases` order.
    case tone(Int)
    case previousVersion, nextVersion, anotherVersion

    /// Digits 1…6 by virtual key code: they are not in order on the keyboard's codes.
    nonisolated static let digitCodes: [UInt16] = [18, 19, 20, 21, 23, 22]

    nonisolated static func from(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, rewriting: Bool) -> PolishKey? {
        let command = modifiers.contains(.command)
        switch keyCode {
        case 36, 76: return command ? .pasteHere : .replace
        case 53: return .close
        case 126: return .up
        case 125: return .down
        case 48: return .switchMode
        case 8 where command: return .copy
        case 51 where !rewriting: return .toggle
        case 123 where rewriting: return .previousVersion
        case 124 where rewriting: return .nextVersion
        case 15 where rewriting && !command: return .anotherVersion
        default:
            if rewriting, !command, let index = digitCodes.firstIndex(of: keyCode) { return .tone(index) }
            return nil
        }
    }
}

/// The polish card's window: floating, on every Space and over full-screen
/// apps, and non-activating — it takes the keys while the app the text came
/// from stays the active one, so Replace writes back into it. It exists only
/// while a polish is open.
final class PolishPanel: NSPanel {
    /// Keys the card answers; every other key is swallowed, never typed into the app below.
    var onKey: ((PolishKey) -> Void)?
    var rewriting: () -> Bool = { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 390, height: 200),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        // The card draws its own shadow, in the shape of its corners.
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if let key = PolishKey.from(keyCode: event.keyCode, modifiers: event.modifierFlags, rewriting: rewriting()) {
            onKey?(key)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onKey?(.close)
    }
}
