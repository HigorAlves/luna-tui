import Testing
import Foundation
@testable import LunaDesign

/// A message bubble's markdown was parsed in `body`: every pass of every
/// bubble, block by block, for text that had not changed.
@MainActor
@Suite
struct MarkdownCacheTests {

    @Test func theSameTextIsParsedOnce() {
        let cache = MarkdownCache(limit: 8)
        let text = "# Title\n\nSome **bold** prose.\n\n- one\n- two"
        let first = cache.document(for: text)
        let second = cache.document(for: text)
        #expect(cache.parseCount == 1)
        #expect(first.blocks == second.blocks)
        #expect(first.blocks == MarkdownParser.parse(text))
    }

    /// Inline markdown is attributed with the blocks, not on each pass.
    /// `inline(_:)` falls back to the parser for a run not held, so the held runs are read directly.
    @Test func aDocumentHoldsItsInlineRuns() {
        let document = MarkdownDocument("Some **bold** prose.\n\n- an *item*\n\n> a `quote`\n\n## A _heading_")
        let runs = ["Some **bold** prose.", "an *item*", "a `quote`", "A _heading_"]
        #expect(Set(runs).isSubset(of: Set(document.runTexts)))
        for run in runs {
            #expect(document.inline(run) == MarkdownParser.inline(run), "\(run)")
        }
        #expect(String(document.inline("Some **bold** prose.").characters) == "Some bold prose.")
    }

    /// Bounded: the oldest text makes room, and is parsed again if it returns.
    @Test func theOldestTextMakesRoom() {
        let cache = MarkdownCache(limit: 2)
        _ = cache.document(for: "a")
        _ = cache.document(for: "b")
        _ = cache.document(for: "c")
        #expect(cache.parseCount == 3)
        _ = cache.document(for: "c")
        _ = cache.document(for: "b")
        #expect(cache.parseCount == 3, "the two newest are held")
        _ = cache.document(for: "a")
        #expect(cache.parseCount == 4, "the oldest was let go")
    }

    /// A reply being written is a new text at every beat: kept, each beat
    /// pushed a finished bubble out, and the thread parsed itself again as
    /// the reply went on. A streaming text is parsed and not kept.
    @Test func aTextStillBeingWrittenIsNotKept() {
        let cache = MarkdownCache(limit: 2)
        _ = cache.document(for: "a")
        _ = cache.document(for: "b")
        for i in 0..<10 { _ = cache.document(for: "stream \(i)", keep: false) }
        #expect(cache.parseCount == 12)
        _ = cache.document(for: "a")
        _ = cache.document(for: "b")
        #expect(cache.parseCount == 12, "the stream pushed nothing out")
        _ = cache.document(for: "stream 9")
        #expect(cache.parseCount == 13, "and was not kept itself")
    }
}
