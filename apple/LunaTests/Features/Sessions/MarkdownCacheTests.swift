import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign

/// A message bubble's markdown was parsed in `body`: every pass of every
/// bubble, block by block, for text that had not changed.
@MainActor
@Suite(.serialized, .tags(.ui))
struct MarkdownCacheTests {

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

    /// A session shows forty bubbles: fewer places than that and each pass
    /// would push out what the next bubble needs.
    @Test func theSharedCacheHoldsAWholeThread() {
        let cache = MarkdownCache.shared
        let run = UUID().uuidString
        let thread = (0..<ConversationReader.maxMessages).map { "message \($0) \(run)" }
        let before = cache.parseCount
        for _ in 0..<3 { for text in thread { _ = cache.document(for: text) } }
        #expect(cache.parseCount - before == ConversationReader.maxMessages)
    }
}
