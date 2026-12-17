import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A long prompt (a pasted log) folds to its first lines in the thread, with Show all.
struct LongPromptTests {
    private func lines(_ n: Int) -> String { (1...n).map { "[10:02:\($0)] line \($0)" }.joined(separator: "\n") }

    @Test func overTwelveLinesFoldsToTheFirstSix() {
        let text = lines(38)
        #expect(LongPrompt.folds(text))
        #expect(LongPrompt.folded(text) == lines(6))
        #expect(LongPrompt.showAll(text) == "Show all 38 lines")
        #expect(!LongPrompt.folds(lines(12)), "twelve lines read whole")
    }

    @Test func overNineHundredCharactersFoldsToo() {
        let long = String(repeating: "word ", count: 200)
        #expect(LongPrompt.folds(long))
        #expect(LongPrompt.folded(long).count <= LongPrompt.shownCharacters + 1, "one long line is cut, with an ellipsis")
        #expect(LongPrompt.folded(long).hasSuffix("…"))
        #expect(LongPrompt.showAll(long) == "Show all 1 line")
        #expect(!LongPrompt.folds("Fix the failing routing test."))
    }
}
