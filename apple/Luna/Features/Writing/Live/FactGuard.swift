import Foundation
import NaturalLanguage

/// The facts a rewrite has that the original doesn't: names, numbers, days,
/// links. A rewrite that adds one is not kept — the model may word things,
/// it may not make promises the user never wrote.
enum FactGuard {

    /// Lowercased, in the order they appear in the rewrite. `dates: false`
    /// for translations, where "sexta" becoming "Friday" is the point.
    static func addedFacts(original: String, rewrite: String, dates: Bool = true) -> [String] {
        let known = original.lowercased()
        var out: [String] = []
        for fact in facts(in: rewrite, dates: dates) where !known.contains(fact) && !out.contains(fact) {
            out.append(fact)
        }
        return out
    }

    static func facts(in text: String, dates: Bool) -> [String] {
        var found: [(Int, String)] = []
        let ns = text as NSString

        // Links, addresses, phone numbers and dates.
        var types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber]
        if dates { types.insert(.date) }
        var claimed: [NSRange] = []
        if let detector = try? NSDataDetector(types: types.rawValue) {
            for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                found.append((match.range.location, ns.substring(with: match.range).lowercased()))
                claimed.append(match.range)
            }
        }

        // Numbers outside what was already taken.
        if let numbers = try? NSRegularExpression(pattern: #"\d[\d.,:/]*\d|\d"#) {
            for match in numbers.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where !claimed.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                found.append((match.range.location, ns.substring(with: match.range)))
            }
        }

        // People, places and organisations.
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag) {
                let r = NSRange(range, in: text)
                if !claimed.contains(where: { NSIntersectionRange($0, r).length > 0 }) {
                    found.append((r.location, String(text[range]).lowercased()))
                }
            }
            return true
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
