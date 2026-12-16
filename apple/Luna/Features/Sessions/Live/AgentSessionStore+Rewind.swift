import Foundation
import LunaCore
import BuddyEngine

@MainActor
extension AgentSessionStore {
    // MARK: - The terminal view (Labs: Session tools)


    struct TerminalOpen: LocalizedError {
        var errorDescription: String? { TerminalSession.closeFirst }
    }

    /// The terminal view takes the session, only while it rests: its own
    /// process (and a warm spare) is put away so the CLI in the terminal is the only one.
    func openTerminal(_ id: UUID) -> Bool {
        guard flags.isOn(.sessionsPro), let idx = index(id), TerminalSession.refusal(sessions[idx]) == nil,
              !terminals.contains(id) else { return false }
        readers[id]?.cancel(); readers[id] = nil
        transports[id]?.stop(); transports[id] = nil
        terminals.insert(id)
        return true
    }

    /// The terminal view closed: what its transcript gained comes into the thread, and the composer works again.
    func closeTerminal(_ id: UUID, tail: [AgentMessage]) {
        terminals.remove(id)
        guard let idx = index(id), !tail.isEmpty else { return }
        sessions[idx].messages += tail
        sessions[idx].lastActivity = Date()
    }

    // MARK: - Going back (docs/notch/SESSION-ROADMAP.md §3)

    struct Busy: LocalizedError {
        var errorDescription: String? { "Wait for the turn to end, or stop it, before going back." }
    }

    /// The agent's conversation started over from `kept`, the same for every
    /// engine: its process stopped, its own id dropped, and the next turn
    /// handed the conversation as text (Apple's runner carries the messages).
    func restart(_ id: UUID, keeping kept: [AgentMessage]) {
        guard let idx = index(id) else { return }
        readers[id]?.cancel(); readers[id] = nil
        transports[id]?.stop(); transports[id] = nil
        sessions[idx].messages = kept + sessions[idx].messages.filter { $0.waiting != nil }
        sessions[idx].agentSessionId = nil
        sessions[idx].handoff = sessions[idx].kind == .apple ? nil : Self.handoff(kept)
        sessions[idx].plan = []
        sessions[idx].status = .idle
        keep(id)
    }

    /// Rewind to before `prompt`: the conversation from there on is dropped
    /// and, with `files`, the folder put back to its checkpoint. The prompt's
    /// words come back for the composer. From the user's confirm only.
    func rewind(_ id: UUID, to prompt: UUID, files: Bool) async throws -> String? {
        sender.spoken[id] = nil
        guard let idx = index(id) else { return nil }
        guard !sessions[idx].isBusy else { throw Busy() }
        guard let m = sessions[idx].messages.first(where: { $0.id == prompt }) else { return nil }
        if files, let tree = m.checkpoint { try await SessionCheckpoints.restore(tree, folder: sessions[idx].cwd) }
        guard let i = index(id) else { return nil }
        // What it drops can still be recalled (↑, Sent messages).
        sessions[i].rewound = Array((sessions[i].rewound + SentPrompt.dropped(by: prompt, in: sessions[i].messages)).suffix(SentPrompt.rewoundKept))
        restart(id, keeping: SessionBranch.before(prompt, in: sessions[i].messages))
        return m.text
    }

    /// Edit and resend: the session as it was kept as a branch beside it, then
    /// the conversation from `prompt` on dropped and `text` sent in its place.
    /// The files stay. Returns the branch's id.
    @discardableResult
    func editAndResend(_ id: UUID, prompt: UUID, text: String) async throws -> UUID? {
        guard let idx = index(id) else { return nil }
        guard !sessions[idx].isBusy else { throw Busy() }
        let branch = keepBranch(of: id)
        guard let i = index(id) else { return branch }
        restart(id, keeping: SessionBranch.before(prompt, in: sessions[i].messages))
        try await send(text, to: id, steer: false)
        return branch
    }

    /// A copy of the session as it stands, in the same branch group: its earlier answer, kept.
    func keepBranch(of id: UUID) -> UUID? {
        guard let idx = index(id) else { return nil }
        let group = sessions[idx].branchGroup ?? UUID()
        sessions[idx].branchGroup = group
        guard let copyId = fork(id) else { return nil }
        if let c = index(copyId) {
            sessions[c].title = sessions[idx].title
            sessions[c].branchGroup = group
            sessions[c].agentSessionId = sessions[idx].agentSessionId
            sessions[c].handoff = nil
        }
        return copyId
    }

    /// A session joining (or leaving, nil) a comparison.
    func setCompare(_ group: UUID?, base: URL?, for id: UUID) {
        guard let idx = index(id) else { return }
        sessions[idx].compareGroup = group
        sessions[idx].compareBase = base
        keep(id)
    }

    /// The sessions of a comparison, in the order they started.
    func compared(with id: UUID) -> [AgentSession] {
        guard let group = sessions.first(where: { $0.id == id })?.compareGroup else { return [] }
        return sessions.filter { $0.compareGroup == group }
    }

    /// Stop on a background process: the agent's own stop (Claude's `stop_task`), from the click only.
    func stopProcess(_ pid: String, in id: UUID) async -> Bool {
        guard let transport = transports[id] else { return false }
        return await transport.stopProcess(pid)
    }
}
