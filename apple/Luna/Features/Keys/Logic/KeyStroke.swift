import Foundation

/// One key, as a surface registers it and a press is read into: a letter's
/// case is Shift's (never Caps Lock's), a symbol is what the layout types, ⌃
/// and ⌘ are part of it, so a key registered without them never hears them.
struct KeyStroke: Hashable, Sendable {
    enum Named: String, Hashable, Sendable {
        case up, down, left, right, space, tab, delete
        case pageUp = "pageup", pageDown = "pagedown"
        case `return` = "enter", escape = "esc"

        var keycap: String {
            switch self {
            case .up: "↑"
            case .down: "↓"
            case .left: "←"
            case .right: "→"
            case .space: "space"
            case .tab: "⇥"
            case .delete: "⌫"
            case .return: "↩"
            case .pageUp: "⇞"
            case .pageDown: "⇟"
            case .escape: "esc"
            }
        }
    }

    enum Key: Hashable, Sendable {
        case named(Named)
        case character(Character)
    }

    struct Modifiers: OptionSet, Sendable {
        let rawValue: Int
        static let shift = Modifiers(rawValue: 1)
        static let control = Modifiers(rawValue: 2)
        static let option = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
    }

    let key: Key
    /// A named key's alone (⇧⇥): a character has it in its case or its symbol.
    let shift: Bool
    let control: Bool
    let command: Bool

    init(_ character: Character, control: Bool = false, command: Bool = false) {
        key = .character(character); shift = false; self.control = control; self.command = command
    }

    init(_ named: Named, shift: Bool = false, control: Bool = false, command: Bool = false) {
        key = .named(named); self.shift = shift; self.control = control; self.command = command
    }

    /// The digit a range's key was pressed with: 1 in "1-8" is the first.
    var digit: Int? {
        guard case .character(let c) = key, c.isASCII, !control, !command else { return nil }
        return c.wholeNumberValue
    }

    /// A character that is no letter or digit, with no modifier: what ⌥ may type.
    var isSymbol: Bool {
        guard case .character(let c) = key, !control, !command else { return false }
        return !c.isLetter && !c.isNumber
    }

    var keycap: String {
        let key = switch key {
        case .named(let n): n.keycap
        case .character(let c): String(c)
        }
        return (control ? "⌃" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }
}

/// A press as it arrives: its stroke, whether ⌥ typed it, whether the key is
/// held down and repeating.
struct KeyInput: Hashable, Sendable {
    var stroke: KeyStroke
    /// ⌥ is how some layouts type [ ] @ $: it counts for a registered symbol only (`KeyTable`).
    var option: Bool
    /// The key is held: only moving repeats.
    var repeating: Bool

    init(_ stroke: KeyStroke, option: Bool = false, repeating: Bool = false) {
        self.stroke = stroke; self.option = option; self.repeating = repeating
    }

    /// A character press. ⌥ with ⌃ or ⌘ is never a surface's: it is the system's and Luna's shortcuts.
    static func read(characters: String, modifiers: KeyStroke.Modifiers, repeating: Bool = false) -> KeyInput? {
        guard var c = characters.first, allowed(modifiers) else { return nil }
        if modifiers.contains(.control) {
            // ⌃D arrives as its control code (4), ⌃Y as 0x19: back to the letter it is.
            if let code = c.asciiValue, (1...26).contains(code) { c = Character(UnicodeScalar(code + 0x60)) }
        } else if c == "\u{19}" {
            // ⇧⇥ as AppKit sends it, and the keypad's Enter.
            return KeyInput(KeyStroke(.tab, shift: true), repeating: repeating)
        } else if c == "\u{3}" {
            return read(named: .return, modifiers: modifiers, repeating: repeating)
        } else if c == "\u{7F}" || c == "\u{8}" {
            // ⌫ is DEL as a key event has it, BS as SwiftUI's key has it.
            return read(named: .delete, modifiers: modifiers, repeating: repeating)
        }
        if c.isLetter {
            let cased = modifiers.contains(.shift) ? c.uppercased() : c.lowercased()
            if cased.count == 1, let one = cased.first { c = one }
        }
        return KeyInput(KeyStroke(c, control: modifiers.contains(.control), command: modifiers.contains(.command)),
                        option: modifiers.contains(.option), repeating: repeating)
    }

    /// A named press: ⌥ with it is the system's.
    static func read(named: KeyStroke.Named, modifiers: KeyStroke.Modifiers, repeating: Bool = false) -> KeyInput? {
        guard !modifiers.contains(.option) else { return nil }
        return KeyInput(KeyStroke(named, shift: modifiers.contains(.shift), control: modifiers.contains(.control),
                                  command: modifiers.contains(.command)), repeating: repeating)
    }

    private static func allowed(_ m: KeyStroke.Modifiers) -> Bool {
        !m.contains(.option) || m.isDisjoint(with: [.control, .command])
    }
}

/// What a binding answers to: one stroke, two after a g or z prefix, or a
/// key in the x menu only.
enum KeySequence: Hashable, Sendable {
    case one(KeyStroke)
    case chord(KeyStroke, KeyStroke)
    case menu(KeyStroke)

    /// The keys that open a two-key sequence.
    static let prefixes: Set<Character> = ["g", "z"]

    var keycap: String {
        switch self {
        case .one(let s): s.keycap
        case .chord(let a, let b): a.keycap + b.keycap
        case .menu(let s): "x " + s.keycap
        }
    }

    /// The key that ends it: what a row run with no press (a click) stands for.
    var stroke: KeyStroke {
        switch self {
        case .one(let s), .menu(let s), .chord(_, let s): s
        }
    }

    /// The key that runs it while the x menu is open; a two-key sequence has none.
    var menuStroke: KeyStroke? {
        switch self {
        case .one(let s), .menu(let s): s
        case .chord: nil
        }
    }

    /// `"a"`, `"h / left"`, `"gg"`, `"1-8"`, `"ctrl+d"`, `"shift+tab"`, `"x P"` (in the x menu); nil when any part is not a key.
    static func parse(_ written: String) -> [KeySequence]? {
        var out: [KeySequence] = []
        for part in written.components(separatedBy: " / ") {
            if let range = range(part) {
                out += range.map { .one(KeyStroke(Character(String($0)))) }
            } else if let one = sequence(part) {
                out.append(one)
            } else {
                return nil
            }
        }
        return out
    }

    /// The keys as a keycap shows them: "1–8", "h ←".
    static func keycap(_ written: String) -> String {
        written.components(separatedBy: " / ").map { part in
            range(part).map { "\($0.lowerBound)–\($0.upperBound)" } ?? sequence(part)?.keycap ?? part
        }.joined(separator: " ")
    }

    private static func range(_ part: String) -> ClosedRange<Int>? {
        let c = Array(part)
        guard c.count == 3, c[1] == "-", let lo = KeyStroke(c[0]).digit, let hi = KeyStroke(c[2]).digit, lo < hi else { return nil }
        return lo...hi
    }

    private static func sequence(_ part: String) -> KeySequence? {
        if let stroke = stroke(part) { return .one(stroke) }
        let c = Array(part)
        if c.count == 2, prefixes.contains(c[0]), c[1] != " " { return .chord(KeyStroke(c[0]), KeyStroke(c[1])) }
        if c.count == 3, part.hasPrefix("x ") { return .menu(KeyStroke(c[2])) }
        return nil
    }

    private static func stroke(_ part: String) -> KeyStroke? {
        if part.count == 1, let c = part.first { return c == " " ? nil : KeyStroke(c) }
        if let n = KeyStroke.Named(rawValue: part) { return KeyStroke(n) }
        for (word, control) in [("ctrl+", true), ("cmd+", false)] where part.hasPrefix(word) {
            let rest = String(part.dropFirst(word.count))
            if rest.count == 1, let c = rest.first { return KeyStroke(c, control: control, command: !control) }
            return KeyStroke.Named(rawValue: rest).map { KeyStroke($0, control: control, command: !control) }
        }
        if part.hasPrefix("shift+") { return KeyStroke.Named(rawValue: String(part.dropFirst(6))).map { KeyStroke($0, shift: true) } }
        return nil
    }
}
