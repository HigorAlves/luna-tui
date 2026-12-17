import Foundation
import LunaDesign

/// Find in a session's thread (⌘F, Labs: Session tools): every match in the prompts, the
/// replies and the thinking, top to bottom; "Also tool output" adds what each tool ran
/// and said. Stepping wraps, and a match inside folded work names the turn to open.
enum ThreadFind {
    enum Scope: Hashable, Sendable { case messages, alsoTools }
    /// Which text of the message matched: its words, or a tool's command and output.
    enum Field: Equatable, Sendable { case text, toolDetail, toolOutput }

    struct Match: Equatable, Sendable {
        let message: UUID
        let field: Field
        /// Where it starts in that text, in characters, and how long it is.
        let offset: Int
        let length: Int
        /// Its place among the matches in the same text: the one lit solid when current.
        let ordinal: Int
    }

    nonisolated static func matches(_ query: String, in messages: [AgentMessage], scope: Scope) -> [Match] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var out: [Match] = []
        func add(_ text: String, _ field: Field, of message: UUID) {
            for (n, r) in ranges(of: query, in: text).enumerated() {
                out.append(Match(message: message, field: field, offset: text.distance(from: text.startIndex, to: r.lowerBound),
                                 length: text.distance(from: r.lowerBound, to: r.upperBound), ordinal: n))
            }
        }
        for m in messages {
            switch m.role {
            case .user, .assistant, .thought:
                add(m.text, .text, of: m.id)
            case .tool:
                guard scope == .alsoTools, let t = m.tool else { continue }
                add(t.detail, .toolDetail, of: m.id)
                add(t.output ?? "", .toolOutput, of: m.id)
            case .marker:
                continue
            }
        }
        return out
    }

    /// Every place the words are, ignoring case and accents.
    nonisolated static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        FindHighlight.ranges(of: query, in: text)
    }

    /// The next or previous match, round the end; the first step goes to the first (or the last).
    nonisolated static func step(_ current: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current < count else { return forward ? 0 : count - 1 }
        return (current + (forward ? 1 : count - 1)) % count
    }

    nonisolated static func counter(current: Int?, count: Int) -> String {
        guard count > 0 else { return "No matches" }
        return "\((current ?? 0) + 1) of \(count)"
    }

    /// The turn whose folded work holds the match, to open as you step there: a tool's row, or
    /// a note written before the turn's answer. Nil when the match shows unfolded.
    nonisolated static func turnToOpen(_ match: Match, in messages: [AgentMessage]) -> UUID? {
        // Turns as `Turn.split` cuts them: a new one at each prompt (or the first message).
        var turn: UUID?
        var lastAnswer: [UUID: UUID] = [:]
        var owner: UUID?
        var role: AgentMessage.Role?
        for m in messages {
            if turn == nil, m.role == .marker { continue }   // markers before the first turn open none
            if m.role == .user || turn == nil { turn = m.id }
            if m.role == .assistant, let turn { lastAnswer[turn] = m.id }
            if m.id == match.message { owner = turn; role = m.role }
        }
        guard let owner, let role else { return nil }
        switch role {
        case .tool: return owner
        case .assistant: return lastAnswer[owner] == match.message ? nil : owner
        default: return nil
        }
    }
}
