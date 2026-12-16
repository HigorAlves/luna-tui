import Foundation

/// "Same ask, two tools", pure and tool-neutral: whether another chat
/// tool's open item (`ChatAsk`) is clearly the one in front of you, decided
/// cheaply and conservatively from what's in memory. An open item from a
/// person, within `window` of this one, that names the same link or the
/// same ticket key, or shares at least two words no other open item in
/// either tool uses. Two candidates equally close: neither (no guess).
enum ChatSameAsk {
    nonisolated static let window: TimeInterval = 6 * 3600

    /// `mine`: the item's text with its context; `at`: its latest message;
    /// `asks`: the other tool's open items; `others`: the texts of this
    /// tool's other open items.
    nonisolated static func find(_ mine: String, at: Date, among asks: [ChatAsk], others: [String]) -> ChatAsk? {
        let candidates = asks.filter { s in
            !s.isBot && s.hydrated && !s.settled && s.doneAt == nil && abs(s.at.timeIntervalSince(at)) <= window
        }
        guard !candidates.isEmpty else { return nil }
        var scored: [(ChatAsk, Int)] = []
        for s in candidates {
            let rest = others + asks.filter { $0.id != s.id && !$0.settled }.map(\.text)
            let score = evidence(mine, s.text, others: rest)
            if score >= 2 { scored.append((s, score)) }
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }) else { return nil }
        guard scored.filter({ $0.1 == best.1 }).count == 1 else { return nil }
        return best.0
    }

    /// How sure: a shared link or ticket key counts 3, each shared rare word 1.
    nonisolated static func evidence(_ a: String, _ b: String, others: [String]) -> Int {
        let la = links(a), lb = links(b)
        let ka = keys(a), kb = keys(b)
        var score = (la.isDisjoint(with: lb) ? 0 : 3) + (ka.isDisjoint(with: kb) ? 0 : 3)
        let common = words(a).intersection(words(b))
        if !common.isEmpty {
            let elsewhere = others.reduce(into: Set<String>()) { $0.formUnion(words($1)) }
            score += common.subtracting(elsewhere).count
        }
        return score
    }

    /// Links, without their scheme, query or trailing slash.
    nonisolated static func links(_ s: String) -> Set<String> {
        let found = (try? NSRegularExpression(pattern: #"https?://[^\s<>()"']+"#))?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? []
        return Set(found.compactMap { Range($0.range, in: s).map { String(s[$0]) } }.compactMap { raw in
            guard let u = URL(string: raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))), let host = u.host else { return nil }
            var path = u.path
            while path.hasSuffix("/") { path.removeLast() }
            return host.lowercased() + path
        })
    }

    /// Ticket keys: "LUNA-48".
    nonisolated static func keys(_ s: String) -> Set<String> {
        let found = (try? NSRegularExpression(pattern: #"\b[A-Z][A-Z0-9]{1,9}-[0-9]+\b"#))?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? []
        let notKeys: Set<String> = ["UTF", "ISO", "SHA", "RFC", "MD", "COVID"]
        return Set(found.compactMap { Range($0.range, in: s).map { String(s[$0]) } }.filter { k in
            !notKeys.contains(String(k.prefix { $0 != "-" }))
        })
    }

    /// The words that can say what a message is about: four letters or
    /// more, no mention, no common word; "crashes" is "crash".
    nonisolated static func words(_ s: String) -> Set<String> {
        let unmentioned = s.replacingOccurrences(of: #"@\S+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        var out = Set<String>()
        for raw in unmentioned.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == ".") }) {
            var w = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard w.count >= 4, !stopWords.contains(w), w.contains(where: \.isLetter) else { continue }
            if w.hasSuffix("es"), w.count > 5, !w.hasSuffix("ses") { w.removeLast(2) } else if w.hasSuffix("s"), w.count > 4, !w.hasSuffix("ss") { w.removeLast() }
            if !stopWords.contains(w) { out.insert(w) }
        }
        return out
    }

    nonisolated static let stopWords: Set<String> = [
        "about", "after", "again", "also", "anyone", "anything", "been", "before", "being", "both", "busy", "came", "cannot", "come",
        "could", "does", "doing", "done", "each", "even", "every", "from", "going", "good", "have", "having", "hello", "help", "here",
        "into", "just", "know", "last", "like", "look", "looks", "made", "make", "many", "mine", "more", "most", "much", "need", "needs",
        "news", "next", "nope", "okay", "only", "other", "ours", "over", "please", "really", "same", "seen", "send", "should", "some",
        "soon", "still", "sure", "take", "than", "thank", "thanks", "that", "their", "them", "then", "there", "these", "they", "thing",
        "think", "this", "those", "time", "today", "tomorrow", "tonight", "too", "very", "want", "were", "what", "when", "where", "which",
        "while", "will", "with", "would", "yeah", "your", "yours", "linking", "link",
    ]
}
