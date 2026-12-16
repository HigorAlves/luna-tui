import Foundation

/// The composer's Sent messages list, pure: what you sent in this session or in every session,
/// newest first, found by its words; each row's #M, time, length and whether a rewind took it.
/// Jump shows it in its thread, Put back fills the composer; nothing is sent from it.
enum SentMessages {
    enum Scope: String, Equatable, Sendable { case session, all }

    struct Row: Identifiable, Equatable {
        let session: UUID
        let sessionTitle: String
        let prompt: SentPrompt
        var id: String { "\(session.uuidString)/\(prompt.id.uuidString)" }
    }

    /// The rows for a scope and the words typed in the search.
    nonisolated static func rows(_ sessions: [AgentSession], current: UUID?, scope: Scope, query: String) -> [Row] {
        let picked = scope == .all ? sessions : sessions.filter { $0.id == current }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = picked.flatMap { s in
            SentPrompt.history(s.messages, rewound: s.rewound).map { Row(session: s.id, sessionTitle: s.title, prompt: $0) }
        }
        let found = q.isEmpty ? all : all.filter { $0.prompt.text.localizedCaseInsensitiveContains(q) }
        // One session's history is already newest first; across sessions, time decides.
        guard scope == .all else { return found }
        return found.enumerated().sorted { a, b in
            switch (a.element.prompt.sentAt, b.element.prompt.sentAt) {
            case let (x?, y?) where x != y: return x > y
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// The row's second line: "#M2 · 10:15 · 38 lines", "Rewound · 09:58"; in All, the session first.
    nonisolated static func meta(_ p: SentPrompt, title: String?) -> String {
        var parts: [String] = []
        if let title { parts.append(title) }
        if p.rewound { parts.append("Rewound") } else if let n = p.number { parts.append(MessageNumbers.label(n)) }
        if let time = ReplyText.time(p.sentAt) { parts.append(time) }
        let n = lines(p.text)
        if n > 1 { parts.append("\(n) lines") }
        return parts.joined(separator: " · ")
    }

    nonisolated static func lines(_ text: String) -> Int {
        text.split(whereSeparator: \.isNewline).count
    }

    /// The row's first line: the first one with words in it.
    nonisolated static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    /// A rewound prompt has no place left in the thread to go to.
    nonisolated static func canJump(_ p: SentPrompt) -> Bool { !p.rewound && p.number != nil }

    nonisolated static let searchPrompt = "Search sent messages"
    nonisolated static let empty = "Nothing sent yet."
    nonisolated static let noMatch = "No sent message has those words."
}
