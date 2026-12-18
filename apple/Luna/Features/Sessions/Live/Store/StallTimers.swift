import Foundation

/// The waits behind `StallWatch`: each session's last event, and each working
/// session's one-shot wait for quiet. Deciding who is quiet stays the store's.
@MainActor
final class StallTimers {
    private var lastEvent: [UUID: Date] = [:]
    private let timers = KeyedTasks()
    let after: TimeInterval

    private let now: () -> Date
    /// How the wait is made, and the clock it reads; a test steps both.
    private let sleep: @MainActor (Duration) async -> Void

    init(after: TimeInterval, now: @escaping () -> Date = Date.init,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.after = after
        self.now = now
        self.sleep = sleep
    }

    func has(_ id: UUID) -> Bool { timers.has(id) }
    func noteEvent(_ id: UUID) { lastEvent[id] = now() }
    func stop(_ id: UUID) { timers.cancel(id) }
    func forget(_ id: UUID) { timers.cancel(id); lastEvent[id] = nil }

    /// A working session's wait, from its last event; `quiet` is called with
    /// that event's time once `after` passed with none.
    func follow(_ id: UUID, quiet: @escaping @MainActor (Date) -> Void) {
        guard !timers.has(id) else { return }
        if lastEvent[id] == nil { lastEvent[id] = now() }
        let after = after, now = now, sleep = sleep
        timers.start(id) { [weak self] in
            while !Task.isCancelled {
                guard let self, let last = self.lastEvent[id] else { return }
                let wait = StallWatch.remaining(lastEvent: last, now: now(), after: after)
                if wait > 0 { await sleep(.seconds(wait)); continue }
                self.timers.finish(id)
                quiet(last)
                return
            }
        }
    }
}
