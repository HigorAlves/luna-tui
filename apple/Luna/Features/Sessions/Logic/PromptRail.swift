import Foundation

/// The prompt rail at the thread's right edge (Labs: Session tools): a dash per prompt where it
/// falls in the thread, the ones find matched lit; "N new below" while you read further up;
/// ⌥↑ ⌥↓ step between your prompts.
enum PromptRail {
    struct Dash: Equatable, Sendable {
        let id: UUID
        let number: Int
        /// How far down the thread it sits, 0 at the top.
        let fraction: Double
        var hit = false
    }

    /// The rail's hover: "#M2 · 10:15" over the prompt's first line.
    struct Preview: Equatable, Sendable {
        let label: String
        let time: String?
        let line: String
    }

    nonisolated static func dashes(_ messages: [AgentMessage], hits: Set<UUID> = []) -> [Dash] {
        let numbers = MessageNumbers.numbers(messages)
        let count = Double(max(1, messages.count))
        return messages.enumerated().compactMap { i, m in
            numbers[m.id].map { Dash(id: m.id, number: $0, fraction: Double(i) / count, hit: hits.contains(m.id)) }
        }
    }

    /// The prompts whose turns hold a match: their dashes light.
    nonisolated static func prompts(with matches: [ThreadFind.Match], in messages: [AgentMessage]) -> Set<UUID> {
        let matched = Set(matches.map(\.message))
        var out: Set<UUID> = []
        var prompt: UUID?
        for m in messages {
            if m.role == .user, m.waiting == nil { prompt = m.id }
            if matched.contains(m.id), let prompt { out.insert(prompt) }
        }
        return out
    }

    /// What arrived to read after the last message seen before you scrolled up: prompts and replies.
    nonisolated static func newBelow(_ messages: [AgentMessage], after lastSeen: UUID?) -> Int {
        guard let lastSeen, let i = messages.firstIndex(where: { $0.id == lastSeen }) else { return 0 }
        return messages[(i + 1)...].filter { ($0.role == .user && $0.waiting == nil) || $0.role == .assistant }.count
    }

    /// The prompt before or after the one in view; from the end, up is the last prompt.
    nonisolated static func step(from current: UUID?, prompts: [UUID], up: Bool) -> UUID? {
        guard let current, let i = prompts.firstIndex(of: current) else { return up ? prompts.last : nil }
        let next = up ? i - 1 : i + 1
        return prompts.indices.contains(next) ? prompts[next] : nil
    }

    nonisolated static func preview(_ prompt: AgentMessage, number: Int) -> Preview {
        Preview(label: MessageNumbers.label(number), time: ReplyText.time(prompt.sentAt), line: ThoughtRow.firstLine(prompt.text))
    }
}
