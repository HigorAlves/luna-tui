import Foundation

/// The follow-ups waiting for the next turn, edited before they run
/// (docs/notch/SESSION-ROADMAP.md §3.11), pure: moved, edited, merged, each in the
/// queue's order and the thread's. Engine-blind: the queue is Luna's own.
enum QueueEdit {
    /// The queue with `message` moved `by` places (negative: earlier), kept inside it.
    nonisolated static func moved(_ queue: [UUID], _ message: UUID, by offset: Int) -> [UUID] {
        guard let from = queue.firstIndex(of: message) else { return queue }
        var q = queue
        q.remove(at: from)
        q.insert(message, at: max(0, min(q.count, from + offset)))
        return q
    }

    /// The messages with those in the queue set in its order, each in one of the queued slots.
    nonisolated static func reordered(_ messages: [AgentMessage], queue: [UUID]) -> [AgentMessage] {
        let slots = messages.indices.filter { queue.contains(messages[$0].id) }
        let byId = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        var out = messages
        for (slot, id) in zip(slots, queue.filter { byId[$0] != nil }) { out[slot] = byId[id]! }
        return out
    }

    /// The text two follow-ups make as one: the first's words, a blank line, the second's.
    nonisolated static func merged(_ first: String, _ second: String) -> String {
        [first, second].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The follow-up after `message` in the queue, the one it merges with.
    nonisolated static func next(_ queue: [UUID], after message: UUID) -> UUID? {
        guard let i = queue.firstIndex(of: message), i + 1 < queue.count else { return nil }
        return queue[i + 1]
    }
}
