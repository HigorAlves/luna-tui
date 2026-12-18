import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The system's spell checker answers before any model: instant, offline, and
/// never asked about a word the user put in their dictionary.
@MainActor
@Suite(.tags(.process))
struct SpellLayerTests {

    @Test func spellingFixesComeFromTheChecker() {
        let fixes = SpellLayer.check("I recieve the mail every day", language: "en", dictionary: [])
        let fix = fixes.first { $0.original == "recieve" }
        #expect(fix?.replacement == "receive")
        #expect(fix?.source == .checker)
        #expect(fix?.kind == .spelling)
        #expect(fix?.rule == "spelling")
        #expect(fix.map { ("I recieve the mail every day" as NSString).substring(with: $0.range) } == "recieve")
    }

    @Test func dictionaryWordsAreNeverFlagged() {
        #expect(SpellLayer.check("Ask Lunaa about it", language: "en", dictionary: ["lunaa"]).isEmpty)
        #expect(!SpellLayer.check("Ask Lunaa about it", language: "en", dictionary: []).isEmpty)
    }

    @Test func cleanTextHasNoFixes() {
        #expect(SpellLayer.check("The quick brown fox jumps over the lazy dog.", language: "en", dictionary: []).isEmpty)
    }

    @Test func fastEnoughToShowAtOnce() {
        let text = Array(repeating: "The quick brown fox jumps over the lazy dog.", count: 22).joined(separator: " ")
        _ = SpellLayer.check("warm up", language: "en", dictionary: [])
        let start = Date()
        _ = SpellLayer.check(text, language: "en", dictionary: [])
        // A hang or a model call takes far longer; a loaded or parallel run can still slow a fast check.
        #expect(Date().timeIntervalSince(start) < 1)
    }
}
