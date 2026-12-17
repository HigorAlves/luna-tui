import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Read aloud (Labs: Session tools, pin 34): a reply's Markdown as words to
/// say, and when it may be said by itself.
struct SpeakableTests {
    @Test func codeAndTablesAreNamedNotRead() {
        let reply = """
        ## The fix

        It was **the layer**, see [the docs](https://example.com/x).

        ```swift
        let x = 1
        ```

        | a | b |
        |---|---|
        | 1 | 2 |
        """
        #expect(Speakable.text(reply) == "The fix.\nIt was the layer, see the docs.\nA code block.\nA table.")
    }

    @Test func pathsAreTheirFileName() {
        #expect(Speakable.text("The release lives in `apple/Luna/Services/HookServer.swift:413`.") == "The release lives in HookServer.swift.")
        #expect(Speakable.text("Open https://github.com/a/b/pull/3 now") == "Open a link now.")
    }

    @Test func listsAreSaidItemByItem() {
        #expect(Speakable.text("- one\n- two\n1. three") == "One.\nTwo.\nThree.")
    }

    @Test func itsLengthIsEstimated() {
        #expect(Speakable.seconds("one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty") == 8)
        #expect(Speakable.clock(48) == "0:48")
        #expect(Speakable.clock(75) == "1:15")
        #expect(Speakable.progress(spoken: 12, of: 48) == "Reading the reply · 0:12 of 0:48")
    }

    @Test func nothingIsSaidByItselfUnlessAsked() {
        #expect(!Speakable.readsByItself(setting: false, appActive: false))
        #expect(!Speakable.readsByItself(setting: true, appActive: true), "only while the window is in the background")
        #expect(Speakable.readsByItself(setting: true, appActive: false))
        #expect(!Speakable.backgroundDefault)
    }
}
