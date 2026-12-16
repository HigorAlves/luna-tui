import Foundation

/// Close when it finishes; close empty sessions (Labs: Session tools), pure.
/// Both close to Previous, never delete, and only with Previous on: a
/// session armed by your click closes three minutes after its turn ends,
/// unless a new turn started, a message waits for one or it waits on you; a
/// new session in a folder closes that folder's sessions that never had a
/// message, when Settings → Sessions says so (off by default).
enum AutoClose {
    nonisolated static let delay: TimeInterval = 180

    nonisolated static func closes(_ s: AgentSession, endedAt: Date, now: Date, after wait: TimeInterval = delay) -> Bool {
        // Idle only: a failed turn stays to be read.
        guard s.closesWhenDone, s.status == .idle,
              s.pendingApproval == nil, s.pendingForm == nil, s.queue.isEmpty else { return false }
        if let started = s.turnStartedAt, started > endedAt { return false }
        return now.timeIntervalSince(endedAt) >= wait
    }

    /// The folder's sessions with nothing said in them, idle, but the new one.
    nonisolated static func empties(in folder: URL, except new: UUID, among sessions: [AgentSession]) -> [UUID] {
        sessions.filter { s in
            // A session never sent anything rests at `.starting`: that is what empty looks like.
            s.id != new && s.cwd.standardizedFileURL.path == folder.standardizedFileURL.path && !s.isBusy
                && s.queue.isEmpty && !s.messages.contains { $0.role == .user || $0.role == .assistant }
        }.map(\.id)
    }
}
