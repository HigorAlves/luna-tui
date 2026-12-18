import Foundation

/// A sleep that ends when the test says so, or at once when its task is
/// cancelled — the way `Task.sleep` ends.
@MainActor
final class ManualSleeper {
    private(set) var asked: [Duration] = []
    private var waiting: [(id: Int, resume: CheckedContinuation<Void, Never>)] = []
    private var next = 0

    var waitingCount: Int { waiting.count }

    func sleep(_ duration: Duration) async {
        asked.append(duration)
        next += 1
        let id = next
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in self.end(id) }
        }
    }

    /// Ends every sleep under way.
    func fire() {
        let all = waiting
        waiting = []
        all.forEach { $0.resume.resume() }
    }

    private func end(_ id: Int) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).resume.resume()
    }

    /// Lets the main actor run until `count` sleeps are under way.
    func untilWaiting(_ count: Int) async {
        for _ in 0..<200 where waiting.count != count { await Task.yield() }
    }

    /// Lets the main actor run until `count` sleeps have been asked for.
    func untilAsked(_ count: Int) async {
        for _ in 0..<200 where asked.count < count { await Task.yield() }
    }
}
