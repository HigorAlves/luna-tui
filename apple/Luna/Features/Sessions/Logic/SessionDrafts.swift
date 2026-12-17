import Foundation

/// What the user typed, per session, in memory (the window's; never saved): switching sessions
/// swaps the composer's text, and a session's sidebar row says it has a draft. Keyed by the
/// sidebar's row id (a session's id, or a terminal session's `claude_…`); nil is the
/// new-session hero.
struct SessionDrafts: Equatable {
    private var texts: [String?: String] = [:]

    /// The longest first line a sidebar row shows before "…".
    nonisolated static let previewLength = 28

    nonisolated func text(forRow row: String?) -> String { texts[row] ?? "" }

    nonisolated mutating func set(_ text: String, forRow row: String?) {
        texts[row] = text.isEmpty ? nil : text
    }

    nonisolated func text(for session: UUID?) -> String { text(forRow: session?.uuidString) }

    nonisolated mutating func set(_ text: String, for session: UUID?) { set(text, forRow: session?.uuidString) }

    /// The pick moved: what was typed is kept for the row left, and the picked row's comes back.
    nonisolated mutating func switching(from old: String?, typed: String, to new: String?) -> String {
        set(typed, forRow: old)
        return text(forRow: new)
    }

    /// The draft's first line, cut for a sidebar row; nil when there is nothing but blanks.
    nonisolated func preview(forRow row: String?) -> String? {
        let first = (texts[row] ?? "").split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
        let line = first.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        guard line.count > Self.previewLength else { return line }
        return String(line.prefix(Self.previewLength)).trimmingCharacters(in: .whitespaces) + "…"
    }

    nonisolated func preview(for session: UUID?) -> String? { preview(forRow: session?.uuidString) }
}
