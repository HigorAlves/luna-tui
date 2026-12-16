import Foundation

/// One in-flight task per session: starting another for the same session
/// replaces (and cancels) the first. The one place the store's one-shot waits
/// (beats, armed sends, quiet retries, auto-close) are kept and cancelled.
@MainActor
final class KeyedTasks {
    private var tasks: [UUID: Task<Void, Never>] = [:]

    func has(_ id: UUID) -> Bool { tasks[id] != nil }

    /// Replaces any task for `id` with `body`.
    func start(_ id: UUID, _ body: @escaping @MainActor () async -> Void) {
        tasks[id]?.cancel()
        tasks[id] = Task { await body() }
    }

    /// Cancels and forgets the task.
    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
    }

    /// Forgets the task without cancelling it (it is the one finishing).
    func finish(_ id: UUID) { tasks[id] = nil }
}
