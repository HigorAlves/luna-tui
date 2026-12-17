import Foundation
import LunaCore
import BuddyEngine

@MainActor
extension AgentSessionStore {
    // MARK: - Shelves (Labs: Session tools)

    func pin(_ id: UUID, _ on: Bool) {
        guard let i = index(id), sessions[i].pinned != on else { return }
        sessions[i].pinned = on
        keep(id)
    }

    func park(_ id: UUID, _ on: Bool) {
        guard let i = index(id), sessions[i].parked != on else { return }
        sessions[i].parked = on
        keep(id)
    }

    /// Hidden until `until` (nil wakes it now); it comes back unread.
    func snooze(_ id: UUID, until: Date?) {
        guard let i = index(id) else { return }
        sessions[i].snoozedUntil = until
        keep(id)
        scheduleSnoozeWake()
    }

    /// The soonest snooze to end.
    var nextSnoozeWake: Date? { SessionShelves.nextWake(sessions.map(\.snoozedUntil), now: Date()) }

    /// Snoozes whose time came: back in the list, unread.
    func wakeSnoozes(now: Date = Date()) {
        for i in sessions.indices {
            guard let until = sessions[i].snoozedUntil, until <= now else { continue }
            sessions[i].snoozedUntil = nil
            sessions[i].unread = true
            keep(sessions[i].id)
        }
        scheduleSnoozeWake()
    }


    func scheduleSnoozeWake() {
        snoozeWake?.cancel()
        guard let next = nextSnoozeWake else { snoozeWake = nil; return }
        snoozeWake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow) + 0.5))
            guard !Task.isCancelled else { return }
            self?.wakeSnoozes()
        }
    }

    /// A session started outside Luna, shown here at rest (Labs: Session
    /// tools): its agent's id kept, so its next message resumes it in its
    /// folder. Shown once: a second ask is the same session.
    @discardableResult
    func adopt(_ outside: OutsideSession) -> UUID {
        if let s = sessions.first(where: { $0.agentSessionId == outside.id && $0.kind == outside.kind }) { return s.id }
        var s = AgentSession(id: UUID(), kind: outside.kind, cwd: URL(fileURLWithPath: outside.folder), title: outside.title,
                             mode: SessionsSettings.defaultMode(outside.kind), agentSessionId: outside.id)
        s.status = .idle
        s.models = modelCatalog.models(for: outside.kind)
        s.messages = outside.messages.map { m in
            var message = AgentMessage(role: m.role == .prompt ? .user : .assistant, text: m.text)
            message.sentAt = m.at
            return message
        }
        s.lastActivity = outside.lastActivity
        sessions.append(s)
        keep(s.id)
        return s.id
    }

    /// Delete for good (after the window's confirmation): out of Previous and the store.
    func deleteForGood(_ id: UUID) {
        previousStore.deleteForGood(id)
    }


    // A choice reaches the agent first; the session is looked up again after,
    // by id: it may have closed, and its place in the list moved.
    func setModel(_ model: String?, for id: UUID) async throws {
        guard index(id) != nil else { return }
        try await transports[id]?.setModel(model)
        if let idx = index(id) {
            if sessions[idx].chosenModel != model {
                let name = ModelNames.chip(chosen: model, effort: nil, kind: sessions[idx].kind, models: sessions[idx].models)
                mark(.model(name), at: idx)
            }
            sessions[idx].chosenModel = model
        }
    }

    func setMode(_ mode: String, for id: UUID) async throws {
        guard index(id) != nil else { return }
        try await transports[id]?.setMode(mode)
        if let idx = index(id) {
            if sessions[idx].mode != mode {
                mark(.mode(AgentComposer.modes(sessions[idx].kind).first { $0.id == mode }?.label ?? mode), at: idx)
            }
            sessions[idx].mode = mode
        }
    }

    /// A quiet line where the session changed course; the next reply opens a bubble of its own.
    func mark(_ marker: ThreadMarker, at idx: Int) {
        sessions[idx].messages.append(AgentMessage(marker: marker))
        sessions[idx].streaming = false
    }

    func setEffort(_ effort: String?, for id: UUID) async throws {
        guard index(id) != nil else { return }
        try await transports[id]?.setEffort(effort)
        if let idx = index(id) { sessions[idx].effort = effort }
    }
}
