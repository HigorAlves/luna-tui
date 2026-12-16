import Foundation

/// One click that adds an ask to the next message (Labs: Session tools).
struct Boost: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    /// The line it adds after the message.
    var line: String
    /// Second opinion: a fork to the other CLI instead of a line.
    var secondOpinion = false
}

/// Boosts (Labs: Session tools, GxLivePage pin 49), pure: four built in and
/// the user's own (per Mac, `BoostStore`), made from any prompt. A pick adds
/// its line to the next message only; Second opinion forks the session to
/// the other CLI, with the conversation's handoff, instead.
enum Boosts {
    nonisolated static let builtIns: [Boost] = [
        Boost(id: "options", title: "Show me options",
              line: "Answer with three options side by side, each with what it costs and what it buys, then say which you'd pick and why."),
        Boost(id: "diagram", title: "Draw it as a diagram", line: "Include a Mermaid flowchart (a ```mermaid block) of it."),
        Boost(id: "second", title: "Second opinion from Codex", line: "", secondOpinion: true),
        Boost(id: "checklist", title: "Make a checklist", line: "End with a Markdown checklist (- [ ]) of the steps, in order."),
    ]

    /// What the fork's first message asks, in the composer for you to send.
    nonisolated static let secondOpinionPrompt = "Give me a second opinion on the last answer: where would you differ, and why?"

    /// The message with the boost's line after it; Second opinion and none leave it as written.
    nonisolated static func apply(_ boost: Boost?, to text: String) -> String {
        guard let boost, !boost.secondOpinion, !boost.line.isEmpty else { return text }
        return text + "\n\n" + boost.line
    }

    /// The CLI a second opinion comes from.
    nonisolated static func secondOpinionEngine(for kind: AgentKind) -> AgentKind? {
        switch kind {
        case .claudeCode: .codex
        case .codex: .claudeCode
        case .apple, .opencode: nil
        }
    }

    /// Its title on this session: Second opinion names the other CLI.
    nonisolated static func title(_ boost: Boost, kind: AgentKind) -> String {
        guard boost.secondOpinion, let other = secondOpinionEngine(for: kind) else { return boost.title }
        return "Second opinion from \(other.displayName)"
    }

    /// What the menu offers on a session: the built-ins (Second opinion only
    /// where there is another CLI), then yours.
    nonisolated static func offered(user: [Boost], kind: AgentKind) -> [Boost] {
        builtIns.filter { !$0.secondOpinion || secondOpinionEngine(for: kind) != nil } + user
    }

    /// Save as Boost: the draft as a boost of your own.
    nonisolated static func make(from prompt: String) -> Boost? {
        let line = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        let first = line.split(whereSeparator: \.isNewline).first.map(String.init) ?? line
        return Boost(id: "user." + UUID().uuidString, title: String(first.prefix(48)), line: line)
    }
}

/// Your boosts, per Mac in defaults as JSON; none read or written in the test host.
@MainActor
@Observable
final class BoostStore {
    static let shared = BoostStore(defaults: HookServer.isTestHost ? nil : .standard)
    nonisolated static let key = "agents.boosts"

    private(set) var mine: [Boost]
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        mine = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Boost].self, from: $0) } ?? []
    }

    func save(_ boost: Boost) {
        if let i = mine.firstIndex(where: { $0.id == boost.id }) { mine[i] = boost } else { mine.append(boost) }
        persist()
    }

    func remove(_ id: String) {
        mine.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(mine) { defaults?.set(data, forKey: Self.key) }
    }
}
