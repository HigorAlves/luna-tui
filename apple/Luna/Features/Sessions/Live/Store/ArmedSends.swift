import Foundation

/// The one-shot waits behind armed sends (`ArmedSend`): each waits for its
/// time, then fires, or, missed by an hour, is skipped. What a send does to the
/// session is the store's; this only keeps the waits.
@MainActor
final class ArmedSends {
    private let timers = KeyedTasks()
    /// False in the test host unless a test asks.
    let enabled: Bool

    init(enabled: Bool) { self.enabled = enabled }

    func cancel(_ id: UUID) { timers.cancel(id) }
    func finish(_ id: UUID) { timers.finish(id) }

    /// One one-shot wait until its time; then `fire`, or `skip` when missed.
    func schedule(_ armed: ArmedSend?, for id: UUID,
                  fire: @escaping @MainActor (ArmedSend) -> Void,
                  skip: @escaping @MainActor (ArmedSend) -> Void) {
        timers.cancel(id)
        guard enabled, let armed, armed.at != nil else { return }
        timers.start(id) {
            // A continuous clock: a wait that spans the Mac's sleep ends at the wake, and is judged then.
            while !Task.isCancelled {
                switch ArmedSend.decide(armed, now: Date()) {
                case .wait(let t): try? await Task.sleep(for: .seconds(t))
                case .fire: fire(armed); return
                case .skip: skip(armed); return
                }
            }
        }
    }
}
