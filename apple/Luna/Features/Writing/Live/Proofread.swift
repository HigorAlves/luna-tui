import Foundation
import FoundationModels

/// What Apple's model answers when it edits. It writes the corrected text —
/// `WordDiff` reads the fixes off the difference — then explains the
/// numbered changes, naming each rule in a few stable words the coach can count.
@Generable
struct Corrected {
    @Guide(description: "The whole text, corrected: every spelling, grammar, capitalization and punctuation mistake fixed, and words a native speaker would not use replaced. Everything else exactly as written.")
    var text: String
    @Guide(description: "How the text sounds, as two or three single words such as friendly, direct, rushed.", .maximumCount(3))
    var tone: [String]
}

@Generable
enum ProofreadKind: String, CaseIterable {
    case grammar, spelling, punctuation, capitalization, clarity, wordChoice, tone
}

@Generable
struct Explanation {
    @Guide(description: "The change's number, as given.")
    var number: Int
    var kind: ProofreadKind
    @Guide(description: "Why the change was made, in one short sentence a language learner understands.")
    var why: String
    @Guide(description: "The rule, in two to five words, worded the same way every time, such as 'should have, not should of' or 'since or for'.")
    var rule: String
}

@Generable
struct Explanations {
    var items: [Explanation]
}

@Generable
struct RewriteResult {
    @Guide(description: "The rewritten text, and nothing else.")
    var text: String
}

@Generable
struct SpokenCoaching {
    @Guide(description: "What the speaker said, said better: the same meaning and facts, shorter sentences.")
    var better: String
    @Guide(description: "One practical tip about how they spoke, under twenty words.")
    var tip: String
}

@Generable
struct LessonDraft {
    @Guide(description: "A short title naming the rule, such as 'Since or for'.")
    var title: String
    @Guide(description: "The rule in one or two short sentences, with a tiny example.")
    var rule: String
    @Guide(description: "Three sentences that each contain this mistake.", .count(3))
    var drills: [String]
    @Guide(description: "The same three sentences, corrected, in the same order.", .count(3))
    var answers: [String]
}
