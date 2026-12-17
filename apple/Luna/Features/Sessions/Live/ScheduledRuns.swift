import Foundation

/// Your schedules at work (Labs: Session tools; Settings → Sessions →
/// Schedules), kept per Mac in defaults. No timer of its own: each next
/// firing is one of `PlanClock`'s boundaries, and the clock calls `fireDue`.
/// A firing missed by an hour or more (the Mac asleep) is skipped and said
/// on its row; never in the test host (no defaults, and the clock is off there).
@MainActor
@Observable
final class ScheduledRuns {
    static let shared = ScheduledRuns(defaults: HookServer.isTestHost ? nil : .standard)

    nonisolated static let key = "agents.schedules"

    private(set) var all: [SessionSchedule]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let calendar: Calendar
    /// Starts one run: its session's id, nil when it couldn't.
    /// The plan's one timer, read when a schedule changes.
    @ObservationIgnored private let clock: @MainActor () -> PlanClock
    @ObservationIgnored private let runner: @MainActor (SessionSchedule) async -> UUID?

    init(defaults: UserDefaults?, calendar: Calendar = .current,
         runner: @escaping @MainActor (SessionSchedule) async -> UUID? = ScheduledRuns.live(),
         clock: @escaping @MainActor () -> PlanClock = { .shared }) {
        self.defaults = defaults
        self.clock = clock
        self.calendar = calendar
        self.runner = runner
        all = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([SessionSchedule].self, from: $0) } ?? []
    }

    func save(_ s: SessionSchedule) {
        if let i = all.firstIndex(where: { $0.id == s.id }) { all[i] = s } else { all.append(s) }
        persist()
    }

    func remove(_ id: UUID) {
        all.removeAll { $0.id == id }
        persist()
    }

    /// The soonest firing after `now`, for `PlanClock`; none while the session tools are off.
    func nextFiring(after now: Date, enabled: Bool) -> Date? {
        guard enabled else { return nil }
        return all.compactMap { SessionSchedule.next($0, after: now, calendar: calendar) }.min()
    }

    /// A boundary came: each firing due runs, or, missed by an hour, is skipped and said.
    func fireDue(now: Date) async {
        for s in all {
            guard let at = SessionSchedule.due(s, now: now, calendar: calendar), let i = all.firstIndex(where: { $0.id == s.id }) else { continue }
            if ArmedSend.decide(ArmedSend(text: s.prompt, at: at), now: now) == .fire {
                all[i].lastFired = at
                persist()
                let id = await runner(s)
                if s.sameSession, let id, let j = all.firstIndex(where: { $0.id == s.id }) { all[j].sessionId = id; persist() }
            } else {
                all[i].lastSkipped = at
                persist()
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(all) { defaults?.set(data, forKey: Self.key) }
        if defaults != nil { clock().reschedule() }
    }

    /// The live run: its same session resumed with the prompt, else a new session started with it.
    static func live(_ store: AgentSessionStore = .shared) -> @MainActor (SessionSchedule) async -> UUID? { { s in
        if s.sameSession, let id = s.sessionId, store.sessions.contains(where: { $0.id == id }) {
            try? await store.send(s.prompt, to: id, steer: false)
            return id
        }
        guard let kind = AgentKind(rawValue: s.engine), SessionSchedule.engines.contains(kind),
              let id = try? await store.open(kind: kind, cwd: URL(fileURLWithPath: s.folder)) else { return nil }
        try? await store.send(s.prompt, to: id)
        return id
    } }
}
