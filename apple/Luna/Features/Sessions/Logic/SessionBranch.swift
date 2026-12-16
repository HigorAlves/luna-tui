import Foundation

/// Where a session goes back to (docs/notch/SESSION-ROADMAP.md §3): fork from a
/// turn, edit and resend, rewind. Pure: which messages stay, and the words of
/// the prompt that comes back to the composer.
enum SessionBranch {
    /// The messages through the end of the turn that `prompt` starts: up to the next prompt, queued ones left out.
    nonisolated static func through(_ prompt: UUID, in messages: [AgentMessage]) -> [AgentMessage] {
        let settled = messages.filter { $0.waiting == nil }
        guard let i = settled.firstIndex(where: { $0.id == prompt }) else { return settled }
        let end = settled[(i + 1)...].firstIndex { $0.role == .user } ?? settled.endIndex
        return Array(settled[..<end])
    }

    /// The messages before `prompt`: what a rewind or an edit keeps.
    nonisolated static func before(_ prompt: UUID, in messages: [AgentMessage]) -> [AgentMessage] {
        let settled = messages.filter { $0.waiting == nil }
        guard let i = settled.firstIndex(where: { $0.id == prompt }) else { return settled }
        return Array(settled[..<i])
    }

    /// A fork's title: "Fork · <title>", or with the engine it moved to.
    nonisolated static func forkTitle(_ title: String, from: AgentKind, to: AgentKind) -> String {
        from == to ? "Fork · \(title)" : "Fork on \(to.displayName) · \(title)"
    }
}
