import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A press read as a stroke: a letter's case is Shift's, never Caps Lock's;
/// ⌃ and ⌘ only count where a key is registered with them, ⌥ only for the
/// symbol it produces. And a binding's keys, parsed from how they are written.
struct KeyStrokeTests {
    private func read(_ characters: String, _ modifiers: KeyStroke.Modifiers = []) -> KeyInput? {
        KeyInput.read(characters: characters, modifiers: modifiers)
    }

    @Test func aLettersCaseIsShiftsNeverCapsLocks() {
        #expect(read("a")?.stroke == KeyStroke("a"))
        #expect(read("A", .shift)?.stroke == KeyStroke("A"))
        #expect(read("A")?.stroke == KeyStroke("a"), "Caps Lock alone types A: still a")
        #expect(read("a", .shift)?.stroke == KeyStroke("A"), "Caps Lock with Shift types a: still A")
        #expect(KeyStroke("a") != KeyStroke("A"))
    }

    @Test func aSymbolIsWhateverTheLayoutTypes() {
        #expect(read("?", .shift)?.stroke == KeyStroke("?"))
        #expect(read("1", .shift)?.stroke == KeyStroke("1"), "French digits are shifted")
        #expect(read("$")?.stroke == KeyStroke("$"))
    }

    @Test func controlIsAStrokeOfItsOwn() {
        #expect(read("\u{4}", .control)?.stroke == KeyStroke("d", control: true), "⌃D arrives as its control code")
        #expect(read("d", .control)?.stroke == KeyStroke("d", control: true))
        #expect(read("d", .control)?.stroke != KeyStroke("d"))
        #expect(read("k", .command)?.stroke == KeyStroke("k", command: true))
    }

    @Test func optionKeepsItsSymbolAndSaysSo() {
        #expect(read("[", .option) == KeyInput(KeyStroke("["), option: true), "⌥5 on a German keyboard")
        #expect(read("å", .option) == KeyInput(KeyStroke("å"), option: true))
        #expect(read("a", [.option, .control]) == nil, "⌃⌥ is the system's and Luna's shortcuts")
        #expect(read("a", [.option, .command]) == nil)
        #expect(KeyInput.read(named: .left, modifiers: .option) == nil)
    }

    @Test func namedKeysKeepShiftLettersDoNot() {
        #expect(KeyInput.read(named: .tab, modifiers: .shift)?.stroke == KeyStroke(.tab, shift: true))
        #expect(KeyInput.read(named: .return, modifiers: [])?.stroke == KeyStroke(.return))
        #expect(read("\u{19}", .shift)?.stroke == KeyStroke(.tab, shift: true), "a back-tab")
        #expect(read("\u{19}", .control)?.stroke == KeyStroke("y", control: true), "⌃Y, not a back-tab")
        #expect(read("\u{3}", .control)?.stroke == KeyStroke("c", control: true), "⌃C, not the keypad")
        #expect(read("\u{3}")?.stroke == KeyStroke(.return), "the keypad's Enter")
        #expect(read("") == nil)
    }

    @Test(arguments: [
        ("a", ["a"]), ("N", ["N"]), ("h / left", ["h", "←"]), ("gg", ["gg"]), ("z o", nil), ("zc / zo", ["zc", "zo"]),
        ("1-3", ["1", "2", "3"]), ("ctrl+d", ["⌃d"]), ("shift+tab", ["⇧⇥"]), ("enter", ["↩"]), ("esc", ["esc"]), ("space", ["space"]),
        ("/", ["/"]), ("-", ["-"]), ("x P", ["x P"]), ("cmd+k", ["⌘k"]), ("delete", ["⌫"]), ("up / down", ["↑", "↓"]),
        ("", nil), ("hello", nil), ("ctrl+", nil), ("3-1", nil), ("ab", nil), ("ctrl+shift+d", nil), ("] / [", ["]", "["]), ("pageup / pagedown", ["⇞", "⇟"]),
    ] as [(String, [String]?)])
    func keysParseFromHowTheyAreWritten(_ written: String, _ caps: [String]?) {
        #expect(KeySequence.parse(written)?.map(\.keycap) == caps)
    }

    @Test func aRangeKnowsWhichDigitWasPressed() {
        #expect(KeyStroke("3").digit == 3)
        #expect(KeyStroke("a").digit == nil)
        #expect(KeyStroke("3", command: true).digit == nil)
    }

    @Test func theCapOfARangeIsOneCap() {
        #expect(KeySequence.keycap("1-8") == "1–8")
        #expect(KeySequence.keycap("h / left") == "h ←")
        #expect(KeySequence.keycap("ctrl+d") == "⌃d")
    }
}
