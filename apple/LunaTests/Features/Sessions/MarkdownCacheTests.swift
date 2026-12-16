import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A message bubble's markdown was parsed in `body`: every pass of every
/// bubble, block by block, for text that had not changed.
@MainActor
@Suite(.serialized)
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

    @Test func anotherTextIsParsedToo() {
        let cache = MarkdownCache(limit: 8)
        _ = cache.document(for: "one")
        _ = cache.document(for: "two")
        #expect(cache.parseCount == 2)
    }

    /// The bubble itself, drawn twice: the second pass finds the document.
    @Test func aBubbleDrawnTwiceIsParsedOnce() {
        let text = "Parsed **once**, on \(UUID().uuidString).\n\n1. first\n2. second"
        let before = MarkdownCache.shared.parseCount
        for _ in 0..<2 {
            let renderer = ImageRenderer(content: MarkdownView(text: text).frame(width: 300).lunaEnvironment())
            #expect(renderer.cgImage != nil)
        }
        #expect(MarkdownCache.shared.parseCount == before + 1)
    }

    /// Inline markdown is attributed with the blocks, not on each pass.
    @Test func aDocumentHoldsItsInlineRuns() {
        let document = MarkdownDocument("Some **bold** prose.\n\n- an *item*\n\n> a `quote`\n\n## A _heading_")
        for run in ["Some **bold** prose.", "an *item*", "a `quote`", "A _heading_"] {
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

    /// A session shows forty bubbles: fewer places than that and each pass
    /// would push out what the next bubble needs.
    @Test func theSharedCacheHoldsAWholeThread() {
        let cache = MarkdownCache(limit: 2 * ConversationReader.maxMessages)
        let thread = (0..<ConversationReader.maxMessages).map { "message \($0)" }
        for _ in 0..<3 { for text in thread { _ = cache.document(for: text) } }
        #expect(cache.parseCount == ConversationReader.maxMessages)
    }
}
