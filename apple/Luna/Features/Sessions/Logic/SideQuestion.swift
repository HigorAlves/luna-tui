import Foundation

/// A side question (Labs: Session tools, the Ghostex study's pin 21): `/btw`
/// asks a hidden, read-only fork of the session, at its last finished turn,
/// on the same engine. The turn under way is never touched; Bring back puts
/// the answer in the composer as a quote, Discard deletes the fork. Pure.
enum SideQuestion {
    nonisolated static let command = "/btw"

    /// "/btw does it retry?" → "does it retry?"; nil for anything else or an empty question.
    nonisolated static func parse(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(command) else { return nil }
        let rest = trimmed.dropFirst(command.count)
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        let question = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return question.isEmpty ? nil : question
    }

    /// The conversation through its last finished turn: nothing still
    /// waiting, and while a turn runs, nothing from its prompt on.
    nonisolated static func kept(_ messages: [AgentMessage], busy: Bool) -> [AgentMessage] {
        var kept = messages.filter { $0.waiting == nil }
        if busy, let last = kept.lastIndex(where: { $0.role == .user }) { kept.removeSubrange(last...) }
        return kept
    }

    /// The read-only mode the fork runs in: plan mode for Claude Code and
    /// Apple's runner, the read-only sandbox for Codex; nil where Luna has none.
    nonisolated static func mode(_ kind: AgentKind) -> String? {
        switch kind {
        case .claudeCode, .apple: "plan"
        case .codex: "read-only"
        case .opencode: nil
        }
    }

    /// What goes to the agent after the question: it only reads, and answers in a few lines.
    nonisolated static let instructions = "\n\n(A side question: answer it briefly from what you know or can read. Change nothing, run nothing that writes, and make no plan.)"

    /// The fork's answer so far: its replies after the question, joined.
    nonisolated static func answer(_ messages: [AgentMessage]) -> String? {
        guard let asked = messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let words = messages[(asked + 1)...].filter { $0.role == .assistant }.map(\.text).joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    /// Bring back: the answer as a quote in the composer, after what is there.
    nonisolated static func broughtBack(_ answer: String, into draft: String) -> String {
        QuoteDraft.adding(answer, to: draft)
    }

    /// Why a side question can't be asked here, or nil when it can.
    nonisolated static func refusal(kind: AgentKind, hasConversation: Bool) -> String? {
        if mode(kind) == nil { return "Side questions need Claude Code, Codex or Apple Intelligence." }
        if !hasConversation { return "Ask it once the session has a finished turn." }
        return nil
    }
}
