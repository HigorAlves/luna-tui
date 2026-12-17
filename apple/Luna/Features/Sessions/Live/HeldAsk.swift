import Foundation

/// A tool call that waits for your click (`SessionAskDesk`, `ProposalDesk`):
/// held up to `holdFor`, then told it is still open; a click after that has
/// no call to answer, and goes to its agent as a message.
@MainActor
final class HeldAsk<Outcome: Sendable> {
    private var waiting: [UUID: (call: UUID, done: CheckedContinuation<Outcome, Never>)] = [:]
    private let holdFor: Duration

    init(holdFor: Duration) { self.holdFor = holdFor }

    func isWaiting(_ id: UUID) -> Bool { waiting[id] != nil }

    /// Waits for the click, up to `holdFor`.
    func wait(_ id: UUID, late: Outcome) async -> Outcome {
        await withCheckedContinuation { (done: CheckedContinuation<Outcome, Never>) in
            let call = UUID()
            waiting[id] = (call, done)
            let limit = holdFor
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                // Another call may wait under the same id by then (a proposal revised): its time is its own.
                guard self?.waiting[id]?.call == call else { return }
                self?.finish(id, late)
            }
        }
    }

    /// The call stops waiting; false when none does.
    @discardableResult
    func finish(_ id: UUID, _ outcome: Outcome) -> Bool {
        guard let done = waiting.removeValue(forKey: id)?.done else { return false }
        done.resume(returning: outcome)
        return true
    }
}
