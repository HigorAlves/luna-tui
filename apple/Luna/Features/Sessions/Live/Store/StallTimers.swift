import Foundation

/// The waits behind `StallWatch`: each session's last event, and each working
/// session's one-shot wait for quiet. Deciding who is quiet stays the store's.
@MainActor
final class StallTimers {
    private var lastEvent: [UUID: Date] = [:]
    private let timers = KeyedTasks()
    let after: TimeInterval

    init(after: TimeInterval) { self.after = after }

    func has(_ id: UUID) -> Bool { timers.has(id) }
    func noteEvent(_ id: UUID) { lastEvent[id] = Date() }
    func stop(_ id: UUID) { timers.cancel(id) }
    func forget(_ id: UUID) { timers.cancel(id); lastEvent[id] = nil }

    /// A working session's wait, from its last event; `quiet` is called with
    /// that event's time once `after` passed with none.
    func follow(_ id: UUID, quiet: @escaping @MainActor (Date) -> Void) {
        guard !timers.has(id) else { return }
        if lastEvent[id] == nil { lastEvent[id] = Date() }
        let after = after
        timers.start(id) { [weak self] in
            while !Task.isCancelled {
                guard let self, let last = self.lastEvent[id] else { return }
                let wait = StallWatch.remaining(lastEvent: last, now: Date(), after: after)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)); continue }
                self.timers.finish(id)
                quiet(last)
                return
            }
        }
    }
}
