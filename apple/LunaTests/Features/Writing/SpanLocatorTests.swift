import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The checker's fixes and the model's, made one list: the model's correction
/// wins where both changed the same words, and the checker fills in the rest.
struct SpanLocatorTests {
    let text = "it should of been in yesterdays build but their was a flaky test"

    private func fix(_ location: Int, _ original: String, _ replacement: String, _ source: Fix.Source,
                     why: String = "", rule: String = "") -> Fix {
        Fix(range: NSRange(location: location, length: (original as NSString).length), original: original,
            replacement: replacement, kind: .spelling, why: why, rule: rule, source: source)
    }

    @Test func theModelsCorrectionWinsWhereBothChangedTheWords() {
        let checker = [fix(21, "yesterdays", "yesterday's", .checker, why: "Spelling.", rule: "spelling")]
        let model = [fix(21, "yesterdays build", "yesterday's build,", .model)]
        let merged = SpanLocator.merge(checker: checker, model: model)
        #expect(merged.map(\.replacement) == ["yesterday's build,"])
    }

    @Test func theCheckerLendsItsReasonToTheSameFix() {
        let checker = [fix(21, "yesterdays", "yesterday's", .checker, why: "Spelling.", rule: "spelling")]
        let model = [fix(21, "yesterdays", "yesterday's", .model)]
        let merged = SpanLocator.merge(checker: checker, model: model)
        #expect(merged.count == 1)
        #expect(merged.first?.why == "Spelling.")
        #expect(merged.first?.source == .model)
    }

    @Test func theCheckerFillsInWhatTheModelLeft() {
        let checker = [fix(42, "their", "there", .checker, why: "Spelling.")]
        let model = [fix(10, "of", "have", .model)]
        #expect(SpanLocator.merge(checker: checker, model: model).map(\.original) == ["of", "their"])
    }

    @Test func applyLeavesOffFixesAndCountsEmojiRight() {
        let t = "👋 hey their friend"
        var fixes = [fix(3, "hey", "Hey", .model), fix(7, "their", "there", .model)]
        fixes[1].isOn = false
        #expect(FixApplier.apply(fixes, to: t) == "👋 Hey their friend")
    }
}
