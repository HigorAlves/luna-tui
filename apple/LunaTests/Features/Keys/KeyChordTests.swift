import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Two-key sequences: the prefix waits for its second key, the strip shows
/// after the delay, esc or a key that completes nothing lets it go.
struct KeyChordTests {
    private let table = KeyTable([DemoKeys.rows(.init())])
    private let g = KeyInput(KeyStroke("g"))

    @Test func aPrefixWaitsThenItsSecondKeyCompletesIt() {
        var chord = KeyChord()
        guard case .waiting(let token) = chord.take(g, in: table) else { Issue.record("g opens a sequence"); return }
        #expect(chord.prefix == KeyStroke("g"))
        #expect(!chord.showsStrip, "nothing before the delay")
        guard case .match(.run(let row)) = chord.take(KeyInput(KeyStroke("s")), in: table) else { Issue.record("gs"); return }
        #expect(row.label == "order columns by stage")
        #expect(chord.prefix == nil)
        chord.delayPassed(token)
        #expect(!chord.showsStrip, "the delay of a sequence that ended shows nothing")
    }

    @Test func theStripShowsOnlyOnceItsOwnDelayHasPassed() {
        var chord = KeyChord()
        guard case .waiting(let first) = chord.take(g, in: table) else { return }
        _ = chord.take(KeyInput(KeyStroke(.escape)), in: table)
        guard case .waiting(let second) = chord.take(g, in: table) else { return }
        chord.delayPassed(first)
        #expect(!chord.showsStrip, "an earlier prefix's delay")
        chord.delayPassed(second)
        #expect(chord.showsStrip)
        _ = chord.take(KeyInput(KeyStroke("g")), in: table)
        #expect(!chord.showsStrip && chord.prefix == nil, "the second key ends it")
        #expect(KeyChord.delay == .milliseconds(400), "luna-tui's WHICH_KEY_DELAY")
    }

    @Test func escOrAnUnknownKeyClearsItAndRunsNothing() {
        var chord = KeyChord()
        _ = chord.take(g, in: table)
        #expect(chord.take(KeyInput(KeyStroke(.escape)), in: table) == .cleared)
        #expect(chord.prefix == nil)
        for second in ["a", "q"] {
            _ = chord.take(g, in: table)
            #expect(chord.take(KeyInput(KeyStroke(Character(second))), in: table) == .unknown("g\(second) is not a key here: gg, gs, gr"), "a after g is not start")
            #expect(chord.prefix == nil)
        }
    }

    @Test func aKeyWithCommandIsTheWindowsAndEndsIt() {
        var chord = KeyChord()
        _ = chord.take(g, in: table)
        #expect(chord.take(KeyInput(KeyStroke("w", command: true)), in: table) == .match(.none), "⌘W still closes the window")
        #expect(chord.prefix == nil)
    }

    @Test func aHeldPrefixIsOnePress() {
        var chord = KeyChord()
        _ = chord.take(g, in: table)
        #expect(chord.take(KeyInput(KeyStroke("g"), repeating: true), in: table) == .held)
        #expect(chord.prefix == KeyStroke("g"), "the repeat of g is not the second g")
    }

    @Test func anOffChordSaysWhyAndEndsIt() {
        var chord = KeyChord()
        let off = KeyTable([DemoKeys.rows(.init(running: true))])
        _ = chord.take(g, in: off)
        guard case .match(.off(_, let why)) = chord.take(KeyInput(KeyStroke("r")), in: off) else { Issue.record("gr is off"); return }
        #expect(why == "one repository")
        #expect(chord.prefix == nil)
    }

    @Test func aSurfaceWithNoSequenceHearsGAsAKey() {
        var chord = KeyChord()
        #expect(chord.take(g, in: KeyTable([DemoViews.rows(true)])) == .match(.none))
        #expect(chord.prefix == nil)
    }

    @Test func lettingGoOfTheLayerClearsIt() {
        var chord = KeyChord()
        _ = chord.take(g, in: table)
        chord.clear()
        #expect(chord.prefix == nil && !chord.showsStrip)
    }
}
