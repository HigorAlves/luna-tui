import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The model writes the corrected text; Swift finds what changed, word by
/// word, so every fix sits exactly on the user's words.
struct WordDiffTests {

    @Test func everyCorrectionBecomesAFixOnTheRightWords() {
        let text = "hey team, i pushed the fix for the login bug, it should of been in yesterdays build but their was a flaky test that block the merge."
        let corrected = "Hey team, I pushed the fix for the login bug. It should have been in yesterday's build, but there was a flaky test that blocked the merge."
        let fixes = WordDiff.fixes(original: text, corrected: corrected)
        #expect(fixes.map { "\($0.original)→\($0.replacement)" } == [
            "hey→Hey", "i→I", "bug, it→bug. It", "of→have", "yesterdays build→yesterday's build,", "their→there", "block→blocked",
        ])
        #expect(FixApplier.apply(fixes, to: text) == corrected)
        let ns = text as NSString
        #expect(fixes.allSatisfy { ns.substring(with: $0.range) == $0.original })
    }

    @Test func anInsertedWordHoldsOnToItsNeighbour() {
        let text = "we need discuss the deadlines"
        let fixes = WordDiff.fixes(original: text, corrected: "we need to discuss the deadlines")
        #expect(fixes.map(\.original) == ["need"])
        #expect(fixes.map(\.replacement) == ["need to"])
        #expect(FixApplier.apply(fixes, to: text) == "we need to discuss the deadlines")
    }

    @Test func aRemovedWordLeavesNoDoubleSpace() {
        let text = "we need to discuss about the deadlines"
        let fixes = WordDiff.fixes(original: text, corrected: "we need to discuss the deadlines")
        #expect(FixApplier.apply(fixes, to: text) == "we need to discuss the deadlines")
    }

    @Test func nothingChangedIsNoFix() {
        #expect(WordDiff.fixes(original: "Thanks for the quick turnaround.", corrected: "Thanks for the quick turnaround.").isEmpty)
    }

    @Test func lineBreaksSurvive() {
        let text = "hi team\n\ni think its ready"
        let fixes = WordDiff.fixes(original: text, corrected: "Hi team\n\nI think it's ready")
        #expect(FixApplier.apply(fixes, to: text) == "Hi team\n\nI think it's ready")
    }

    @Test func aRewriteIsNotAProofread() {
        #expect(WordDiff.isRewrite(original: "move the demo to thursday please",
                                   corrected: "Could we perhaps reschedule our demonstration for later in the week?"))
        #expect(!WordDiff.isRewrite(original: "i think its ready", corrected: "I think it's ready."))
    }

    @Test func kindsFromTheShapeOfTheChange() {
        #expect(WordDiff.kind(original: "hey", replacement: "Hey") == .capitalization)
        #expect(WordDiff.kind(original: "bug, it", replacement: "bug. It") == .punctuation)
        #expect(WordDiff.kind(original: "yesterdays", replacement: "yesterday's") == .punctuation)
        #expect(WordDiff.kind(original: "recieve", replacement: "receive") == .spelling)
        #expect(WordDiff.kind(original: "block", replacement: "blocked") == .grammar)
    }

    @Test func emojiStayInTheirWords() {
        let text = "great job 👋🏽team, see you tommorow"
        let fixes = WordDiff.fixes(original: text, corrected: "great job 👋🏽team, see you tomorrow")
        #expect(fixes.map(\.original) == ["tommorow"])
        #expect(FixApplier.apply(fixes, to: text) == "great job 👋🏽team, see you tomorrow")
    }
}
