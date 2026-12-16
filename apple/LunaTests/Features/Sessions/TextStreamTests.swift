import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// What a message has said so far, by length and hash: a delta is new text,
/// a snapshot says only what the deltas missed.
struct TextStreamTests {
    @Test func aDeltaIsAlwaysNew() {
        var s = TextStream()
        #expect(s.delta("m", "Hel") == "Hel")
        #expect(s.delta("m", "lo") == "lo")
    }

    @Test func aSnapshotSaysOnlyTheMissingTail() {
        var s = TextStream()
        _ = s.delta("m", "Hel")
        #expect(s.snapshot("m", "Hello") == "lo")
        #expect(s.snapshot("m", "Hello") == "", "said already")
    }

    @Test func aSnapshotOfAMessageNeverStreamedIsAllNew() {
        var s = TextStream()
        #expect(s.snapshot("m", "Whole") == "Whole")
    }

    @Test func aSnapshotThatDisagreesSaysNothing() {
        var s = TextStream()
        _ = s.delta("m", "Hello")
        #expect(s.snapshot("m", "Howdy there") == nil, "not what was shown: no guess")
        #expect(s.snapshot("m", "He") == nil, "shorter than what was shown")
    }

    @Test func messagesAreKeptApart() {
        var s = TextStream()
        _ = s.delta("a", "One")
        #expect(s.snapshot("b", "Two") == "Two")
        #expect(s.snapshot("a", "One more") == " more")
    }

    @Test func manyCharactersSurviveTheCut() {
        var s = TextStream()
        _ = s.delta("m", "Olá ")
        #expect(s.snapshot("m", "Olá 👋") == "👋")
    }

    @Test func onlyTheNewestMessagesAreRemembered() {
        var s = TextStream()
        for i in 0..<(TextStream.limit + 1) { _ = s.delta("m\(i)", "x") }
        #expect(s.snapshot("m0", "x") == "x", "the oldest was forgotten, so its snapshot is new")
        #expect(s.snapshot("m\(TextStream.limit)", "x") == "")
    }
}
