import Foundation

/// A reply being streamed reaches `sessions` once a beat, never per piece.
/// Claude hands a reply over a few characters at a time, and every piece was a
/// change of `sessions`: the window, the board and the sidebar re-read
/// themselves for each. The pieces gather for a beat and land as one; thirty a
/// second reads as typing, and costs a thirtieth as much.
@MainActor
final class SessionStreamer {
    static let beat: TimeInterval = 1.0 / 30

    private var gathered: [UUID: String] = [:]
    private let beats = KeyedTasks()
    /// How the wait is made; a test steps it.
    private let sleep: @MainActor (Duration) async -> Void

    init(sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) { self.sleep = sleep }

    /// A piece waits for the beat; `land` is called with the session when it comes.
    func gather(_ piece: String, for id: UUID, land: @escaping @MainActor (UUID) -> Void) {
        gathered[id, default: ""] += piece
        guard !beats.has(id) else { return }
        beats.start(id) { [weak self] in
            await self?.sleep(.seconds(Self.beat))
            guard !Task.isCancelled else { return }
            self?.beats.finish(id)
            land(id)
        }
    }

    /// Ends the beat and hands over what was gathered since the last one.
    func take(_ id: UUID) -> String? {
        beats.cancel(id)
        return gathered.removeValue(forKey: id)
    }

    /// Forgets the session's beat and gathered pieces.
    func clear(_ id: UUID) {
        beats.cancel(id)
        gathered[id] = nil
    }
}
