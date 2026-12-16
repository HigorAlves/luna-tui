import Foundation

/// Words picked out of a reply, into the composer (Labs: Session tools): a quote block (`> …`
/// per line) at the draft's top, above what was being written; a second quote follows the first;
/// Reply heads it "Re: #M2", the prompt the reply answered.
enum QuoteDraft {
    nonisolated static func quote(_ selection: String) -> String {
        selection.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                let l = line.trimmingCharacters(in: .whitespaces)
                return l.isEmpty ? ">" : "> " + l
            }
            .joined(separator: "\n")
    }

    nonisolated static func adding(_ selection: String, to draft: String, reply number: Int? = nil) -> String {
        guard !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return draft }
        let block = (number.map { "Re: " + MessageNumbers.label($0) + "\n" } ?? "") + quote(selection)
        let (quotes, body) = split(draft)
        return (quotes.isEmpty ? "" : quotes + "\n\n") + block + "\n\n" + body
    }

    /// The draft's quotes so far (the lines from its top that quote, or head a quote), and the rest.
    nonisolated static func split(_ draft: String) -> (quotes: String, body: String) {
        let lines = draft.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var end = 0, i = 0
        while i < lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.hasPrefix(">") || isReplyHead(l) { end = i + 1 }
            else if !l.isEmpty { break }
            i += 1
        }
        let quotes = lines[..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = lines[end...].joined(separator: "\n").trimmingCharacters(in: .newlines)
        return (quotes, body)
    }

    /// The prompt whose reply holds the words, newest first: what Reply names.
    nonisolated static func number(of selection: String, in messages: [AgentMessage]) -> Int? {
        let needle = squeezed(selection)
        guard !needle.isEmpty else { return nil }
        let numbers = MessageNumbers.numbers(messages)
        var prompt: Int?
        var found: Int?
        for m in messages {
            if let n = numbers[m.id] { prompt = n }
            if m.role == .assistant, let prompt, squeezed(ReplyText.plain(m.text)).contains(needle) { found = prompt }
        }
        return found
    }

    nonisolated private static func isReplyHead(_ line: String) -> Bool {
        line.hasPrefix("Re: #M") && MessageNumbers.reference(String(line.dropFirst(4))) != nil
    }

    nonisolated private static func squeezed(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
