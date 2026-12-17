import Foundation

/// Drafts put aside (GxComposer.dc.html, pin 29), per session in memory (the window's; never saved):
/// ⌘S in the box stashes what is typed and clears it, the Stashed chip lists them newest first, and a
/// pick brings one back, putting what was typed meanwhile aside in its place. Keyed as
/// `SessionDrafts` is: a session's id, a terminal session's `claude_…`, nil for the hero.
struct DraftStash: Equatable {
    struct Entry: Equatable, Identifiable, Sendable {
        let id: UUID
        let text: String
    }

    private var stashes: [String?: [Entry]] = [:]

    /// Puts the text aside; false when there is nothing but blanks.
    nonisolated mutating func stash(_ text: String, row: String?) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        stashes[row, default: []].append(Entry(id: UUID(), text: text))
        return true
    }

    nonisolated func list(row: String?) -> [Entry] { (stashes[row] ?? []).reversed() }

    /// The stashed text for the box, taken out of the list; what was typed meanwhile is stashed instead.
    nonisolated mutating func restore(_ id: UUID, row: String?, current: String) -> String? {
        guard let i = stashes[row]?.firstIndex(where: { $0.id == id }), let entry = stashes[row]?.remove(at: i) else { return nil }
        _ = stash(current, row: row)
        return entry.text
    }

    nonisolated static func chip(_ count: Int) -> String { "Stashed · \(count)" }
}
