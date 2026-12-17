import SwiftUI

/// Matches lit in a text: each one tinted, the current one solid.
public enum FindHighlight {
    public nonisolated static let tint = Color(red: 1, green: 0.77, blue: 0).opacity(0.35)
    public nonisolated static let solid = Color(red: 1, green: 0.77, blue: 0)

    /// `current` counts the text's matches from zero; nil lights none solid. Also says how many there were.
    public nonisolated static func apply(_ text: AttributedString, query: String?, current: Int? = nil) -> (text: AttributedString, count: Int) {
        guard let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (text, 0) }
        let plain = String(text.characters)
        let ranges = ranges(of: query, in: plain)
        guard !ranges.isEmpty else { return (text, 0) }
        var out = text
        for (n, r) in ranges.enumerated() {
            let from = out.characters.index(out.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: r.lowerBound))
            let to = out.characters.index(from, offsetBy: plain.distance(from: r.lowerBound, to: r.upperBound))
            out[from..<to].backgroundColor = n == current ? solid : tint
            if n == current { out[from..<to].foregroundColor = .black }
        }
        return (out, ranges.count)
    }

    public nonisolated static func count(_ text: String, query: String?) -> Int {
        guard let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
        return ranges(of: query, in: text).count
    }

    /// Every place the words are, ignoring case and accents.
    public nonisolated static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while from < text.endIndex,
              let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            out.append(r)
            from = r.upperBound > r.lowerBound ? r.upperBound : text.index(after: r.lowerBound)
        }
        return out
    }
}
