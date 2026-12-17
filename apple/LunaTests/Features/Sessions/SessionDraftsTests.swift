import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Each session keeps what you typed; switching never mixes or loses it.
struct SessionDraftsTests {
    private let a = UUID(), b = UUID()

    @Test func eachSessionKeepsItsOwn() {
        var d = SessionDrafts()
        d.set("fix the hook", for: a)
        d.set("charts", for: b)
        #expect(d.text(for: a) == "fix the hook")
        #expect(d.text(for: b) == "charts")
        #expect(d.text(for: nil) == "", "the new-session hero has its own")
        d.set("", for: a)
        #expect(d.text(for: a) == "")
        #expect(d.preview(for: a) == nil)
    }

    @Test func thePreviewIsTheFirstLineCut() {
        var d = SessionDrafts()
        d.set("also cover the empty session case please\nand more", for: a)
        #expect(d.preview(for: a) == "also cover the empty session…")
        d.set("   \n  ", for: b)
        #expect(d.preview(for: b) == nil, "blank is no draft")
    }

    /// The sidebar's rows and the window's pick are strings: a terminal session's too.
    @Test func aTerminalSessionKeepsItsOwnByRowId() {
        var d = SessionDrafts()
        d.set("for the terminal", forRow: "claude_abc")
        d.set("hero", forRow: nil)
        #expect(d.text(forRow: "claude_abc") == "for the terminal")
        #expect(d.text(forRow: nil) == "hero")
        #expect(d.text(for: a) == "")
        d.set("mine", for: a)
        #expect(d.text(forRow: a.uuidString) == "mine", "a session's row id is its id")
    }

    /// Switching swaps the composer's text: the one left is kept, the one picked comes back.
    @Test func switchingSwapsTheText() {
        var d = SessionDrafts()
        d.set("for b", for: b)
        let shown = d.switching(from: a.uuidString, typed: "for a", to: b.uuidString)
        #expect(shown == "for b")
        #expect(d.text(for: a) == "for a")
        #expect(d.switching(from: b.uuidString, typed: "", to: a.uuidString) == "for a")
        #expect(d.text(for: b) == "", "an emptied composer leaves no draft")
    }
}
