import Foundation
import SwiftUI

/// A prompt the user sent, as ↑ recall and Sent messages list it: one still in the thread (with
/// its #M), or one a rewind dropped, kept beside the session so it can come back.
struct SentPrompt: Equatable, Sendable, Codable, Identifiable {
    var id = UUID()
    var text: String
    var sentAt: Date?
    var rewound = false
    /// Its #M while it is still in the thread; a rewound prompt has none.
    var number: Int? = nil

    init(id: UUID = UUID(), text: String, sentAt: Date?, rewound: Bool = false, number: Int? = nil) {
        self.id = id; self.text = text; self.sentAt = sentAt; self.rewound = rewound; self.number = number
    }

    /// The thread's sent prompts (never a queued or steering one) and the rewound ones, newest first.
    nonisolated static func history(_ messages: [AgentMessage], rewound: [SentPrompt]) -> [SentPrompt] {
        let numbers = MessageNumbers.numbers(messages)
        let sent = messages.enumerated().compactMap { i, m -> (Int, SentPrompt)? in
            guard m.role == .user, m.waiting == nil else { return nil }
            return (i, SentPrompt(id: m.id, text: m.text, sentAt: m.sentAt, number: numbers[m.id]))
        }
        // Rewound prompts have no place in the thread: their time puts them in order.
        let all = sent.map { (date: $0.1.sentAt, order: $0.0, prompt: $0.1) }
            + rewound.map { (date: $0.sentAt, order: -1, prompt: SentPrompt(id: $0.id, text: $0.text, sentAt: $0.sentAt, rewound: true)) }
        return all.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?) where x != y: return x > y
            default: return a.order > b.order
            }
        }.map(\.prompt)
    }

    /// The user prompts a rewind to `prompt` drops, as kept for recall.
    nonisolated static func dropped(by prompt: UUID, in messages: [AgentMessage]) -> [SentPrompt] {
        guard let i = messages.firstIndex(where: { $0.id == prompt }) else { return [] }
        return messages[i...].filter { $0.role == .user && $0.waiting == nil }
            .map { SentPrompt(text: $0.text, sentAt: $0.sentAt, rewound: true) }
    }

    /// How many rewound prompts a session keeps.
    nonisolated static let rewoundKept = 50
}

/// ↑ in the window's composer: back through what was sent, newest first, only from an empty box or
/// one still showing a recalled prompt; ↓ forward, and past the newest the draft as it was; esc puts
/// the draft back. Editing a recalled prompt makes it the draft.
struct PromptRecall: Equatable {
    /// The place in the history shown; nil while not recalling.
    private(set) var index: Int? = nil
    /// The draft as it was before the first ↑.
    private(set) var saved = ""

    nonisolated var isRecalling: Bool { index != nil }

    /// Only a plain arrow: ⌥↑ and ⌥↓ step the thread's prompts.
    nonisolated static func takes(modifiers: EventModifiers) -> Bool { modifiers.isEmpty }

    /// Whether the box still shows the recalled prompt; an edit ends the recall.
    nonisolated private mutating func settle(_ history: [SentPrompt], draft: String) {
        guard let i = index else { return }
        if !history.indices.contains(i) || history[i].text != draft { index = nil }
    }

    /// The text ↑ puts in the box, or nil when ↑ is not the recall's.
    nonisolated mutating func up(_ history: [SentPrompt], draft: String) -> String? {
        settle(history, draft: draft)
        guard !history.isEmpty else { return nil }
        if let i = index {
            index = min(i + 1, history.count - 1)
        } else {
            guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            saved = draft
            index = 0
        }
        return history[index!].text
    }

    /// The text ↓ puts in the box, or nil when ↓ is not the recall's.
    nonisolated mutating func down(_ history: [SentPrompt], draft: String) -> String? {
        settle(history, draft: draft)
        guard let i = index else { return nil }
        if i == 0 {
            index = nil
            return saved
        }
        index = i - 1
        return history[i - 1].text
    }

    /// esc while recalling: the draft back. Nil when not recalling, so esc stays someone else's.
    nonisolated mutating func escape(draft: String) -> String? {
        guard index != nil else { return nil }
        index = nil
        return saved
    }

    /// The line over the box: "2 of 14 · sent 10:15 in this session"; nil once edited.
    nonisolated func caption(_ history: [SentPrompt], draft: String) -> String? {
        guard let i = index, history.indices.contains(i), history[i].text == draft else { return nil }
        let p = history[i]
        var words = "\(i + 1) of \(history.count)"
        if let time = ReplyText.time(p.sentAt) { words += " · sent \(time)" }
        words += p.rewound ? " · rewound" : " in this session"
        return words
    }
}
