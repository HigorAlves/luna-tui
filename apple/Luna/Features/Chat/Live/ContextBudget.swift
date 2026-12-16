import Foundation

/// How much of a window's text fits the model's context, counted in tokens.
enum ContextBudget {

    /// The share of the model's context a window's text may take: 40 %, because
    /// the rest holds the instructions, the two tools' schemas, the conversation
    /// and the reply.
    static func tokens(forContext context: Int) -> Int { context * 2 / 5 }

    /// About three characters a token, where the system cannot count.
    static func estimate(_ text: String) -> Int { (text.count + 2) / 3 }

    /// Said after text that was cut, so the model does not answer as if it had
    /// read the whole window.
    static let cutNote = "[The rest of the window is left out: it is too long to read here.]"

    /// `text` if it fits in `tokens`, else its longest prefix that does, taken
    /// back to the last paragraph, line or sentence end so the model never reads
    /// half a sentence. `count` is the model's own counter in the app; a binary
    /// search on the prefix keeps it to a few calls.
    static func fit(_ text: String, tokens: Int, count: (String) async -> Int) async -> (text: String, cut: Bool) {
        if await count(text) <= tokens { return (text, false) }

        let characters = Array(text)
        // The longest prefix that fits: `low` always fits, `high` never does.
        var low = 0, high = characters.count
        while high - low > 1 {
            let mid = (low + high) / 2
            if await count(String(characters[..<mid])) <= tokens { low = mid } else { high = mid }
        }
        let end = lastBreak(in: characters, before: low) ?? low
        let kept = String(characters[..<end])
        return (kept.trimmingCharacters(in: .whitespacesAndNewlines), true)
    }

    /// Where the last paragraph, line or sentence ends within the first `limit`
    /// characters: after a newline, or after a full stop, question or
    /// exclamation mark that whitespace follows.
    private static func lastBreak(in characters: [Character], before limit: Int) -> Int? {
        var i = limit - 1
        while i >= 0 {
            let c = characters[i]
            if c.isNewline { return i }
            if ".!?".contains(c), i + 1 < characters.count, characters[i + 1].isWhitespace { return i + 1 }
            i -= 1
        }
        return nil
    }
}
