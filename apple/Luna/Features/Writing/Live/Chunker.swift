import Foundation
import NaturalLanguage

/// A piece of a long text, and where it starts in it (UTF-16).
struct Chunk: Equatable, Sendable {
    var text: String
    var offset: Int
}

/// Long text cut into pieces the on-device model can take: at blank lines
/// first, then at sentences, and at the budget itself for a sentence longer
/// than it. The pieces, joined, are the text.
enum Chunker {
    static func chunks(_ text: String, budget: Int) -> [Chunk] {
        let ns = text as NSString
        guard ns.length > budget, budget > 0 else { return [Chunk(text: text, offset: 0)] }

        // The smallest pieces that may not be split further: paragraphs that
        // fit, else their sentences, else budget-long cuts.
        var pieces: [NSRange] = []
        for paragraph in paragraphs(ns) {
            if paragraph.length <= budget { pieces.append(paragraph); continue }
            for sentence in sentences(ns, in: paragraph) {
                if sentence.length <= budget { pieces.append(sentence); continue }
                var start = sentence.location
                while start < NSMaxRange(sentence) {
                    let length = min(budget, NSMaxRange(sentence) - start)
                    pieces.append(NSRange(location: start, length: length))
                    start += length
                }
            }
        }

        // Packed greedily back up to the budget.
        var out: [Chunk] = []
        var current: NSRange?
        for piece in pieces {
            if let c = current, c.length + piece.length <= budget {
                current = NSRange(location: c.location, length: c.length + piece.length)
            } else {
                if let c = current { out.append(Chunk(text: ns.substring(with: c), offset: c.location)) }
                current = piece
            }
        }
        if let c = current { out.append(Chunk(text: ns.substring(with: c), offset: c.location)) }
        return out
    }

    /// Paragraphs with the blank lines after them, so the pieces cover the text.
    private static func paragraphs(_ ns: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var start = 0
        while start < ns.length {
            let gap = ns.range(of: "\n\n", options: .literal, range: NSRange(location: start, length: ns.length - start))
            guard gap.location != NSNotFound else { break }
            var end = NSMaxRange(gap)
            while end < ns.length, ns.character(at: end) == 10 { end += 1 }
            out.append(NSRange(location: start, length: end - start))
            start = end
        }
        if start < ns.length { out.append(NSRange(location: start, length: ns.length - start)) }
        return out
    }

    /// The sentences of `range`, with the spaces after them; together they cover it.
    private static func sentences(_ ns: NSString, in range: NSRange) -> [NSRange] {
        let text = ns as String
        guard let swiftRange = Range(range, in: text) else { return [range] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var bounds: [Int] = []
        tokenizer.enumerateTokens(in: swiftRange) { token, _ in
            bounds.append(NSRange(token, in: text).location)
            return true
        }
        guard !bounds.isEmpty else { return [range] }
        bounds[0] = range.location
        bounds.append(NSMaxRange(range))
        return zip(bounds, bounds.dropFirst()).compactMap { start, end in
            end > start ? NSRange(location: start, length: end - start) : nil
        }
    }
}
