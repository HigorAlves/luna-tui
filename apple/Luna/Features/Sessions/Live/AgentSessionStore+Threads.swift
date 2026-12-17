import Foundation
import LunaCore
import BuddyEngine

@MainActor
extension AgentSessionStore {
    // MARK: - A coordinator and its threads (Labs: Session tools, `ThreadReports`)


    /// A thread's report joins its coordinator's line, and goes now if it is free.
    func report(_ report: ThreadReports.Report, to coordinator: UUID) {
        guard index(coordinator) != nil else { return }
        pendingReports[coordinator, default: []].append(report)
        deliverReports(coordinator)
    }

    /// The session's plan, as `plan_write` left its steps.
    func setPlan(_ steps: [PlanStep], for id: UUID) {
        guard let i = index(id), sessions[i].plan != steps else { return }
        sessions[i].plan = steps
        keep(id)
    }

    /// A coordinator's Work list, as `work_update` left it.
    func setWork(_ work: [WorkItem], for id: UUID) {
        guard let i = index(id), sessions[i].work != work else { return }
        sessions[i].work = work
        keep(id)
    }

    /// `thread_report`: what the thread said goes now, and its turn's end says nothing more.
    func threadReported(_ text: String, from thread: UUID) -> Bool {
        guard let s = sessions.first(where: { $0.id == thread }), let lead = s.coordinator else { return false }
        reportedThisTurn.insert(thread)
        report(ThreadReports.Report(thread: thread, name: s.title, text: text, at: Date()), to: lead)
        return true
    }

    func deliverReports(_ coordinator: UUID) {
        guard let s = sessions.first(where: { $0.id == coordinator }), let pending = pendingReports[coordinator],
              !terminals.contains(coordinator),
              let text = ThreadReports.deliver(pending, coordinatorBusy: s.isBusy || sender.handing.contains(coordinator)) else { return }
        pendingReports[coordinator] = nil
        Task { try? await self.send(text, to: coordinator, steer: false, yours: false) }
    }

    // MARK: - Secrets (Labs: Session tools)

    /// The user gave this session a secret by that name (`SessionAskDesk.give`).
    func noteSecret(_ name: String, for id: UUID) {
        guard let i = index(id), !sessions[i].secretNames.contains(name) else { return }
        sessions[i].secretNames.append(name)
        keep(id)
    }

    /// What each spawn of the session reads into its child's environment: its
    /// secrets from the Keychain, read then; none while the session tools are off.
    func secretLookup(_ id: UUID) -> @Sendable () async -> [String: String] {
        { [weak self] in
            await MainActor.run { () -> [String: String] in
                guard let self, self.flags.isOn(.sessionsPro),
                      let names = self.sessions.first(where: { $0.id == id })?.secretNames, !names.isEmpty else { return [:] }
                return self.secrets.environment(for: id, names: names)
            }
        }
    }
}
