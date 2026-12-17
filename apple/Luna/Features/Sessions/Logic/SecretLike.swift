import Foundation

/// A key in the message (GxComposer.dc.html, pin 28), pure: key-like strings found on the Mac before a
/// session's first send of them (Anthropic, OpenAI, GitHub, AWS, Slack, private keys, and a long random
/// value after `key=` or `token=`), never inside a fence marked `example`. Only the masked form is ever
/// shown; nothing here logs, keeps or sends the text. Send anyway is remembered for that key in memory,
/// by a hash that lives as long as the process (`Allowed`), never the key.
enum SecretLike {
    enum Kind: Equatable, Sendable { case anthropic, openai, github, aws, slack, privateKey, assigned }

    struct Match: Equatable, Sendable {
        let kind: Kind
        /// Where the key is in the text; Take it out removes exactly this.
        let range: Range<String.Index>
        let masked: String
        /// The process-local hash of the key, for Send anyway.
        let fingerprint: Int
    }

    /// Keys already let through with Send anyway, by hash.
    struct Allowed: Equatable, Sendable {
        private var hashes: Set<Int> = []
        nonisolated mutating func allow(_ matches: [Match]) { hashes.formUnion(matches.map(\.fingerprint)) }
        nonisolated func contains(_ m: Match) -> Bool { hashes.contains(m.fingerprint) }
    }

    private struct Shape {
        let kind: Kind
        /// Capture 1 is the key itself; what comes before it only marks where a key may start.
        let regex: Regex<AnyRegexOutput>
    }

    /// No word character, dash or underscore just before a key: "the-sk-project" is no key.
    nonisolated private static let edge = #"(?:^|[^A-Za-z0-9_-])"#

    // Built from strings: the shapes stay readable as data.
    nonisolated(unsafe) private static let shapes: [Shape] = [
        Shape(kind: .privateKey, regex: try! Regex(#"(-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z))"#)),
        Shape(kind: .anthropic, regex: try! Regex(edge + #"(sk-ant-[A-Za-z0-9_-]{20,})"#)),
        Shape(kind: .openai, regex: try! Regex(edge + #"(sk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{32,})"#)),
        Shape(kind: .github, regex: try! Regex(edge + #"(gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})"#)),
        Shape(kind: .aws, regex: try! Regex(edge + #"((?:AKIA|ASIA)[0-9A-Z]{16})(?![A-Z0-9])"#)),
        Shape(kind: .slack, regex: try! Regex(edge + #"((?:xox[abposr]|xapp)-[A-Za-z0-9-]{10,})"#)),
        Shape(kind: .assigned, regex: try! Regex(#"(?i)(?:api[_-]?key|secret|token|password|passwd|key)\s*[=:]\s*["']?([A-Za-z0-9_\-/+=.]{24,})"#)),
    ]

    /// Every key-like string, in text order, overlaps dropped (the first shape wins), none inside an `example` fence.
    nonisolated static func matches(in text: String) -> [Match] {
        let examples = exampleFences(in: text)
        var out: [Match] = []
        for shape in shapes {
            for found in text.matches(of: shape.regex) {
                guard let range = found.output[1].range else { continue }
                if examples.contains(where: { $0.overlaps(range) }) { continue }
                if out.contains(where: { $0.range.overlaps(range) }) { continue }
                let key = String(text[range])
                if shape.kind == .assigned, !looksRandom(key) { continue }
                out.append(Match(kind: shape.kind, range: range, masked: mask(key, kind: shape.kind), fingerprint: key.hashValue))
            }
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// What would still be asked about: the matches not yet let through.
    nonisolated static func held(_ text: String, allowed: Allowed) -> [Match] {
        matches(in: text).filter { !allowed.contains($0) }
    }

    /// Take it out: each match removed from the text, the rest as it was.
    nonisolated static func takingOut(_ matches: [Match], from text: String) -> String {
        var out = text
        for m in matches.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) where m.range.upperBound <= out.endIndex {
            out.removeSubrange(m.range)
        }
        return out
    }

    nonisolated static func title(_ matches: [Match]) -> String {
        if matches.count > 1 { return "This looks like \(matches.count) API keys" }
        return matches.first?.kind == .privateKey ? "This looks like a private key" : "This looks like an API key"
    }

    nonisolated static func detail(_ matches: [Match], agent: String) -> String {
        guard let first = matches.first else { return "" }
        let more = matches.count > 1 ? " and \(matches.count - 1) more" : ""
        return "\(first.masked)\(more) would go to \(agent) and stay in its transcript."
    }

    /// The prefix that names the key's kind, then its last four: "sk-ant-api03-…4f2c".
    nonisolated static func mask(_ key: String, kind: Kind) -> String {
        switch kind {
        case .privateKey:
            // Its header line names it; nothing of the key.
            return String(key.prefix { !$0.isNewline }) + "…"
        case .aws:
            return String(key.prefix(4)) + "…" + String(key.suffix(4))
        case .assigned:
            return String(key.prefix(3)) + "…" + String(key.suffix(4))
        default:
            // Up to the last dash or underscore among the first sixteen characters.
            let head = key.prefix(16)
            let cut = head.lastIndex { $0 == "-" || $0 == "_" }.map { key.index(after: $0) } ?? key.index(key.startIndex, offsetBy: min(4, key.count))
            return String(key[..<cut]) + "…" + String(key.suffix(4))
        }
    }

    /// A value after `key=` that reads as random: letters and digits mixed, not hex alone (a git SHA), and varied.
    nonisolated static func looksRandom(_ value: String) -> Bool {
        let hexOnly = value.allSatisfy(\.isHexDigit)
        guard !hexOnly, value.contains(where: \.isLetter), value.contains(where: \.isNumber) else { return false }
        return entropy(value) >= 3.5
    }

    /// Shannon entropy in bits per character.
    nonisolated static func entropy(_ s: String) -> Double {
        guard !s.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for c in s { counts[c, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0) { sum, c in let p = Double(c) / n; return sum - p * log2(p) }
    }

    /// The ranges of fences marked `example`, so a key written as an example is left alone.
    nonisolated static func exampleFences(in text: String) -> [Range<String.Index>] {
        text.matches(of: /```example[^\n]*\n[\s\S]*?(?:```|\z)/).map(\.range)
    }
}
