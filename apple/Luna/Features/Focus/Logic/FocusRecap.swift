import Foundation

/// Something a focus held for you: an approval or a question still in
/// `HookServer`'s queue, or a line the buddy kept for later. Counts and
/// sources only, never a message's words.
struct FocusHeld: Equatable, Sendable, Identifiable {
    enum Kind: Int, Equatable, Sendable, Comparable {
        case approval, question, message
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    /// The request's id, or the item's ("slack:…"): one entry each.
    let id: String
    let kind: Kind
    /// Who asked: "Claude Code", "Codex", "Slack", "Teams", "GitHub".
    let source: String
    /// A message's priority, "P2"; nil for the rest.
    var priority: String? = nil
    let since: Date

    /// The running card's rows: one per kind, "1 approval" · "Codex · 6 m",
    /// "2 messages" · "P2 · Slack" (the most pressing priority, the sources).
    struct Row: Equatable, Sendable {
        let kind: Kind
        let title: String
        let detail: String
    }

    nonisolated static func rows(_ held: [FocusHeld], now: Date) -> [Row] {
        Dictionary(grouping: held, by: \.kind).sorted { $0.key < $1.key }.map { kind, items in
            let n = items.count
            let noun = switch kind {
            case .approval: n == 1 ? "approval" : "approvals"
            case .question: n == 1 ? "question" : "questions"
            case .message: n == 1 ? "message" : "messages"
            }
            let detail: String
            if kind == .message {
                let top = items.compactMap(\.priority).min()
                let sources = Array(Set(items.map(\.source))).sorted().joined(separator: ", ")
                detail = [top, sources].compactMap { $0 }.joined(separator: " · ")
            } else {
                let oldest = items.min { $0.since < $1.since }!
                let m = max(0, Int(now.timeIntervalSince(oldest.since) / 60))
                detail = "\(oldest.source) · \(m) m"
            }
            return Row(kind: kind, title: "\(n) \(noun)", detail: detail)
        }
    }

    /// The recap's line: "1 approval and 2 messages were held for you".
    nonisolated static func sentence(_ held: [FocusHeld]) -> String? {
        guard !held.isEmpty else { return nil }
        let parts = rows(held, now: Date()).map(\.title)
        let list = parts.count <= 1 ? parts.joined()
            : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        return "\(list) \(held.count == 1 ? "was" : "were") held for you"
    }
}

/// What a paired run did while you focused, as the recap tells it.
struct FocusPairOutcome: Equatable, Sendable {
    enum State: Equatable, Sendable { case working, waiting, finished, failed }
    /// "LUNA-45", or the ticket's title when it has no key.
    let ticket: String
    /// "Claude", "Codex".
    let agent: String
    let state: State
    /// The stage it ran in: "Build".
    var stage: String? = nil
    /// A pull request opened during the focus.
    var pullRequest: Int? = nil

    /// "Claude finished Build on LUNA-45 · PR #29 opened".
    var line: String {
        let verb = switch state {
        case .working: "is still on"
        case .waiting: "waits for you on"
        case .finished: "finished"
        case .failed: "stopped on"
        }
        let what = state == .finished ? [stage, "on \(ticket)"].compactMap { $0 }.joined(separator: " ") : ticket
        let pr = pullRequest.map { " · PR #\($0) opened" } ?? ""
        return "\(agent) \(verb) \(what)\(pr)"
    }
}

/// The end of a focus: what you did, what happened beside you, what was
/// held, and the choice (docs/design/island/island-redesign.html, "Focus" · the end).
struct FocusRecap: Equatable, Sendable {
    /// Which focus of the cycle just ended, from 1, and of how many.
    let index: Int
    let total: Int
    /// "25 m on LUNA-47 · 2 subtasks ticked".
    let headline: String
    let pair: FocusPairOutcome?
    let held: [FocusHeld]
    /// The break the ↩ starts.
    let breakMinutes: Int
    let idea: BreakIdea

    var heldLine: String? { FocusHeld.sentence(held) }

    nonisolated static func make(seconds: TimeInterval, ticket: String?, ticked: Int, completedFocus: Int, cycle: Int,
                                 pair: FocusPairOutcome?, held: [FocusHeld], breakMinutes: Int) -> FocusRecap {
        let n = max(1, cycle)
        let index = ((max(1, completedFocus) - 1) % n) + 1
        var headline = FocusWords.length(seconds: seconds)
        if let ticket { headline += " on \(ticket)" }
        if ticked > 0 { headline += " · \(ticked) subtask\(ticked == 1 ? "" : "s") ticked" }
        return FocusRecap(index: index, total: n, headline: headline, pair: pair, held: held,
                          breakMinutes: breakMinutes, idea: BreakIdea.pick(completedFocus))
    }
}

/// The buddy's break idea: an SF Symbol and a line.
struct BreakIdea: Equatable, Sendable {
    let symbol: String
    let text: String

    static let all: [BreakIdea] = [
        BreakIdea(symbol: "figure.stand", text: "Stand up, look far away"),
        BreakIdea(symbol: "drop", text: "A glass of water"),
        BreakIdea(symbol: "figure.walk", text: "A short walk round the room"),
        BreakIdea(symbol: "wind", text: "Five slow breaths"),
        BreakIdea(symbol: "eye", text: "Close your eyes for a minute"),
    ]

    /// One per focus, in turn: the same focus always gets the same idea.
    nonisolated static func pick(_ n: Int) -> BreakIdea { all[((n % all.count) + all.count) % all.count] }
}
