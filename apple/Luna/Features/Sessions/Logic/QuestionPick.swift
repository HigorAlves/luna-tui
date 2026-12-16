import Foundation

/// A question's card in the window (Labs: Session tools, the Ghostex study's
/// pin 19): the agent's own pick marked, each option's detail and preview,
/// For later, and the pill that says an open question is out of view. Pure:
/// it decides what shows and what ↩ sends, never answers anything itself.
enum QuestionPick {
    /// The agent's word for its pick, as Claude Code writes it in a label.
    nonisolated static let word = "(recommended)"

    /// The recommended option of the question on screen: the index the agent
    /// named, else the option marked default (Codex's), else the one whose
    /// label says "(Recommended)". Nil when it named none.
    nonisolated static func pick(_ q: PendingQuestion) -> Int? {
        guard let item = current(q) else { return nil }
        if let i = item.recommended { return item.options.indices.contains(i) ? i : nil }
        if let i = item.defaults.prefix(item.options.count).firstIndex(of: true) { return i }
        return item.options.firstIndex { $0.lowercased().contains(word) }
    }

    /// A label as the card shows it: without "(Recommended)", which the tag says instead.
    nonisolated static func label(_ option: String) -> String {
        guard let range = option.range(of: word, options: .caseInsensitive) else { return option }
        var out = option
        out.removeSubrange(range)
        return out.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// What ↩ answers: the pick, in the words the agent wrote (it reads its
    /// own label back). Nil with several to tick, or no pick.
    nonisolated static func onReturn(_ q: PendingQuestion) -> String? {
        guard !q.multiSelect, let i = pick(q) else { return nil }
        return q.options[i]
    }

    /// An option's detail line, nil when it has none.
    nonisolated static func detail(_ q: PendingQuestion, option i: Int) -> String? {
        nonEmpty(current(q)?.descriptions, i)
    }

    /// An option's preview, nil when it carries none.
    nonisolated static func preview(_ q: PendingQuestion, option i: Int) -> String? {
        nonEmpty(current(q)?.previews, i)
    }

    /// Whose preview shows: the option under the pointer, else the pick.
    nonisolated static func previewed(_ q: PendingQuestion, hovered: Int?) -> Int? {
        hovered ?? pick(q)
    }

    /// Whether any option of the question on screen carries a preview: the card makes room for it.
    nonisolated static func hasPreviews(_ q: PendingQuestion) -> Bool {
        (current(q)?.previews ?? []).contains { !$0.isEmpty }
    }

    /// For later keeps the notch shut for a question: it still waits in the
    /// queue, counted in Needs you, and nothing is answered.
    nonisolated static func opensNotch(_ id: String, later: Set<String>) -> Bool {
        !later.contains(id)
    }

    /// "1 open question above", when one waits out of view; nil when none does.
    nonisolated static func pill(open: Int, above: Bool) -> String? {
        guard open > 0 else { return nil }
        return "\(open) open question\(open == 1 ? "" : "s") \(above ? "above" : "below")"
    }

    private nonisolated static func current(_ q: PendingQuestion) -> PendingQuestion.Item? {
        q.items.isEmpty ? nil : q.items[min(q.index, q.items.count - 1)]
    }

    private nonisolated static func nonEmpty(_ list: [String]?, _ i: Int) -> String? {
        guard let list, list.indices.contains(i) else { return nil }
        let text = list[i].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : list[i]
    }
}
