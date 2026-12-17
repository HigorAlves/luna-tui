import Foundation

/// What a fix corrects. Each kind has its own dot on the card, the same for every buddy.
enum FixKind: String, Codable, CaseIterable, Sendable {
    case grammar, spelling, punctuation, capitalization, clarity, wordChoice, tone
}

/// One change the card offers. `range` counts UTF-16 units, as `NSString`
/// and `NSSpellChecker` do.
struct Fix: Equatable, Identifiable, Sendable {
    enum Source: Equatable, Sendable { case checker, model }

    var id = UUID()
    var range: NSRange
    var original: String
    var replacement: String
    var kind: FixKind
    /// One line a learner understands.
    var why: String
    /// The rule broken, in a few stable words ("since or for"): what the coach counts.
    var rule: String
    var source: Source
    /// Every fix starts accepted; the user drops the ones they disagree with.
    var isOn = true
}

enum FixApplier {
    /// `text` with every fix that is on, applied from the end so earlier ranges hold.
    static func apply(_ fixes: [Fix], to text: String) -> String {
        let out = NSMutableString(string: text)
        for fix in fixes.filter(\.isOn).sorted(by: { $0.range.location > $1.range.location })
        where NSMaxRange(fix.range) <= out.length {
            out.replaceCharacters(in: fix.range, with: fix.replacement)
        }
        return out as String
    }
}
