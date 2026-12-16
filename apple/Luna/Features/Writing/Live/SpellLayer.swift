import AppKit

/// The system's spell and grammar checker: the first fixes the card shows,
/// in milliseconds, with no model and nothing leaving the Mac.
@MainActor
enum SpellLayer {

    static func check(_ text: String, language: String, dictionary: [String]) -> [Fix] {
        let checker = NSSpellChecker.shared
        let ns = text as NSString
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: tag) }
        let known = Set(dictionary.map { $0.lowercased() })
        let lang = checker.availableLanguages.first { $0 == language || $0.hasPrefix(language + "_") } ?? language

        let types = NSTextCheckingResult.CheckingType.spelling.rawValue | NSTextCheckingResult.CheckingType.grammar.rawValue
        let results = checker.check(text, range: NSRange(location: 0, length: ns.length), types: types,
                                    options: [.orthography: NSOrthography.defaultOrthography(forLanguage: language)],
                                    inSpellDocumentWithTag: tag, orthography: nil, wordCount: nil)
        var fixes: [Fix] = []
        for result in results {
            switch result.resultType {
            case .spelling:
                let word = ns.substring(with: result.range)
                guard !known.contains(word.lowercased()) else { continue }
                let correction = checker.correction(forWordRange: result.range, in: text, language: lang,
                                                    inSpellDocumentWithTag: tag)
                    ?? checker.guesses(forWordRange: result.range, in: text, language: lang,
                                       inSpellDocumentWithTag: tag)?.first
                guard let correction, correction != word else { continue }
                fixes.append(Fix(range: result.range, original: word, replacement: correction, kind: .spelling,
                                 why: "Spelling.", rule: "spelling", source: .checker))
            case .grammar:
                for detail in result.grammarDetails ?? [] {
                    guard let range = (detail[NSGrammarRange] as? NSValue)?.rangeValue,
                          let correction = (detail[NSGrammarCorrections] as? [String])?.first else { continue }
                    let absolute = NSRange(location: result.range.location + range.location, length: range.length)
                    guard NSMaxRange(absolute) <= ns.length else { continue }
                    let original = ns.substring(with: absolute)
                    guard original != correction,
                          !fixes.contains(where: { NSIntersectionRange($0.range, absolute).length > 0 }) else { continue }
                    let why = (detail[NSGrammarUserDescription] as? String) ?? "Grammar."
                    fixes.append(Fix(range: absolute, original: original, replacement: correction, kind: .grammar,
                                     why: why, rule: "grammar", source: .checker))
                }
            default:
                continue
            }
        }
        return fixes.sorted { $0.range.location < $1.range.location }
    }
}
