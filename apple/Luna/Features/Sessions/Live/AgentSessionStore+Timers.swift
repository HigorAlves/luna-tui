import Foundation
import LunaCore
import BuddyEngine

@MainActor
extension AgentSessionStore {
    // MARK: - Armed sends (Labs: Session tools, `ArmedSend`)

    /// Your click arms one send for later; a second replaces the first.
    func arm(_ send: ArmedSend, for id: UUID) {
        guard let i = index(id) else { return }
        sessions[i].armed = send
        keep(id)
        scheduleArmed(id)
    }

    /// Cancel, or a message of yours.
    func disarm(_ id: UUID) {
        armedWaits.cancel(id)
        guard let i = index(id), sessions[i].armed != nil else { return }
        sessions[i].armed = nil
        keep(id)
    }

    /// One one-shot wait until its time; then it goes, or, missed by an hour, is skipped and said.
    func scheduleArmed(_ id: UUID) {
        armedWaits.schedule(sessions.first(where: { $0.id == id })?.armed, for: id,
                            fire: { [weak self] in self?.fireArmed($0, in: id) },
                            skip: { [weak self] in self?.skipArmed($0, in: id) })
    }

    func fireArmed(_ armed: ArmedSend, in id: UUID) {
        armedWaits.finish(id)
        guard let i = index(id), sessions[i].armed?.id == armed.id else { return }
        sessions[i].armed = nil
        mark(.note(ArmedSend.sent(armed)), at: i)
        keep(id)
        Task { try? await self.send(armed.text, to: id, steer: false) }
    }

    func skipArmed(_ armed: ArmedSend, in id: UUID, words: String? = nil) {
        armedWaits.finish(id)
        guard let i = index(id), sessions[i].armed?.id == armed.id else { return }
        sessions[i].armed = nil
        mark(.note(words ?? ArmedSend.skipped(armed)), at: i)
        keep(id)
    }

    func dropArmed(_ armed: ArmedSend, in id: UUID) { skipArmed(armed, in: id, words: ArmedSend.dropped(armed)) }

    // MARK: - Gone quiet (Labs: Session tools, `StallWatch`)

    /// A working session has one one-shot wait, from its last event; any
    /// other status has none and is never quiet.
    func followStall(_ id: UUID) {
        guard let s = sessions.first(where: { $0.id == id }) else { return }
        guard s.status == .working, flags.isOn(.sessionsPro) else {
            stalls.stop(id)
            if quiet[id] != nil { quiet[id] = nil }
            return
        }
        guard !stalls.has(id), quiet[id] == nil else { return }
        stalls.follow(id) { [weak self] last in
            guard let self, let s = self.sessions.first(where: { $0.id == id }), s.status == .working else { return }
            self.quiet[id] = StallWatch.Quiet(session: id, who: "\(s.kind.displayName) in \(s.title)", project: s.cwd.lastPathComponent,
                                              since: last, last: StallWatch.lastLine(s.messages))
        }
    }

    /// Keep waiting: another wait from now.
    func keepWaiting(_ id: UUID) {
        quiet[id] = nil
        stalls.noteEvent(id)
        followStall(id)
    }

    /// Ask where it is, your click: the nudge steered into the turn under way.
    func askWhereItIs(_ id: UUID) async {
        keepWaiting(id)
        try? await send(StallWatch.nudge, to: id, steer: true)
    }

    // MARK: - Closing by itself (Labs: Session tools)

    /// Close when it finishes: armed or not, from your click.
    func closeWhenDone(_ id: UUID, _ on: Bool) {
        guard let i = index(id), sessions[i].closesWhenDone != on else { return }
        sessions[i].closesWhenDone = on
        if !on { autoCloses.cancel(id) }
        keep(id)
    }

    /// The turn ended: in `autoCloseDelay` it closes to Previous, if it still should.
    func armAutoClose(_ id: UUID) {
        guard keepsClosed() else { return }
        let ended = Date(), wait = autoCloseDelay
        autoCloses.start(id) { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, let s = self.sessions.first(where: { $0.id == id }) else { return }
            self.autoCloses.finish(id)
            let seconds = Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18
            if AutoClose.closes(s, endedAt: ended, now: Date(), after: seconds), self.keepsClosed(),
               !ProposalDesk.shared.waits(in: id) { self.close(id) }
        }
    }
}
