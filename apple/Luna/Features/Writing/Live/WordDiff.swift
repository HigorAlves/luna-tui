import Foundation

/// What a correction changed, word by word. The model writes the corrected
/// text — a small model corrects far more reliably than it lists its own
/// edits — and the fixes are read off the difference, each one exactly on the
/// user's words. Its reasons come after, from a second call (`explain`).
enum WordDiff {

    private struct Token {
        let text: String
        let range: NSRange
        /// Compared case- and punctuation-blind for the rewrite check.
        var loose: String { text.trimmingCharacters(in: .punctuationCharacters).lowercased() }
    }

    static func fixes(original: String, corrected: String) -> [Fix] {
        let a = tokens(original), b = tokens(corrected)
        let ns = original as NSString, cs = corrected as NSString
        var out: [Fix] = []

        func add(_ range: NSRange, _ replacement: String) {
            let text = ns.substring(with: range)
            guard text != replacement else { return }
            let kind = kind(original: text, replacement: replacement)
            out.append(Fix(range: range, original: text, replacement: replacement, kind: kind,
                           why: "", rule: defaultRule(kind), source: .model))
        }
        func span(_ tokens: [Token], _ from: Int, _ to: Int) -> NSRange {
            NSRange(location: tokens[from].range.location, length: NSMaxRange(tokens[to].range) - tokens[from].range.location)
        }

        for run in runs(a.map(\.text), b.map(\.text)) {
            let (ai, ae, bi, be) = run
            if ai < ae, bi < be {
                add(span(a, ai, ae - 1), cs.substring(with: span(b, bi, be - 1)))
            } else if ai == ae, bi < be {
                // A word added: it holds on to the word before it (or after, at the start).
                if ai > 0, bi > 0 {
                    add(a[ai - 1].range, cs.substring(with: span(b, bi - 1, be - 1)))
                } else if ai < a.count, be < b.count {
                    add(a[ai].range, cs.substring(with: span(b, bi, be)))
                }
            } else if ai < ae {
                // A word taken out: with the word before it, so no space is left doubled.
                if ai > 0, bi > 0 {
                    add(span(a, ai - 1, ae - 1), b[bi - 1].text)
                } else if ae < a.count, bi < b.count {
                    add(span(a, ai, ae), b[bi].text)
                }
            }
        }
        return out
    }

    /// A correction that kept less than 60 % of the words is a rewrite, not a proofread: it is not used.
    static func isRewrite(original: String, corrected: String) -> Bool {
        let a = tokens(original).map(\.loose), b = tokens(corrected).map(\.loose)
        guard !a.isEmpty, !b.isEmpty else { return !(a.isEmpty && b.isEmpty) }
        return Double(lcsLength(a, b)) / Double(max(a.count, b.count)) < 0.6
    }

    /// What kind of fix a change looks like, before the model explains it.
    static func kind(original: String, replacement: String) -> FixKind {
        if original.lowercased() == replacement.lowercased() { return .capitalization }
        let letters = { (s: String) in String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        if letters(original) == letters(replacement) { return .punctuation }
        let a = original.lowercased(), b = replacement.lowercased()
        if !a.contains(" "), !b.contains(" ") {
            if b.hasPrefix(a) || a.hasPrefix(b) { return .grammar }
            if distance(a, b) <= 2 { return .spelling }
        }
        return .grammar
    }

    static func defaultRule(_ kind: FixKind) -> String {
        switch kind {
        case .capitalization: "capital letters"
        case .punctuation: "punctuation"
        case .spelling: "spelling"
        default: ""
        }
    }

    // MARK: - Private

    private static func tokens(_ text: String) -> [Token] {
        let ns = text as NSString
        var out: [Token] = []
        var start: Int?
        for i in 0...ns.length {
            // Half of a surrogate pair (an emoji) is no scalar on its own, and never a space.
            let isSpace = i == ns.length
                || UnicodeScalar(ns.character(at: i)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
            if isSpace, let s = start {
                let r = NSRange(location: s, length: i - s)
                out.append(Token(text: ns.substring(with: r), range: r))
                start = nil
            } else if !isSpace, start == nil {
                start = i
            }
        }
        return out
    }

    /// Unmatched stretches between matched words: (a from, a to, b from, b to).
    private static func runs(_ a: [String], _ b: [String]) -> [(Int, Int, Int, Int)] {
        let table = lcsTable(a, b)
        var out: [(Int, Int, Int, Int)] = []
        var i = 0, j = 0, ai = 0, bj = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                if ai < i || bj < j { out.append((ai, i, bj, j)) }
                i += 1; j += 1
                ai = i; bj = j
            } else if j < b.count, i == a.count || table[i][j + 1] >= table[i + 1][j] {
                j += 1
            } else {
                i += 1
            }
        }
        if ai < a.count || bj < b.count { out.append((ai, a.count, bj, b.count)) }
        return out
    }

    private static func lcsTable(_ a: [String], _ b: [String]) -> [[Int]] {
        var t = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        return t
    }

    private static func lcsLength(_ a: [String], _ b: [String]) -> Int { lcsTable(a, b)[0][0] }

    /// Edit distance, for telling a misspelling from another word.
    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var previous = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return a.isEmpty ? b.count : row[b.count]
    }
}
