import Foundation
import Observation

/// Closed sessions kept with Restore (Labs: Session tools), newest closed first
/// (`AgentSessionStore` stays the facade): kept at Close, put back at Restore,
/// purged at launch past what Settings → Sessions says, deleted for good.
/// `PreviousSessions` holds the pure rules; `SessionArchive` the disk.
@Observable
@MainActor
final class PreviousSessionsStore {
    private(set) var list: [SavedSession] = []
    @ObservationIgnored private let archive: SessionArchive?
    /// A session deleted for good (Delete for good, a close with Previous off, a purge at launch):
    /// its Live pages go with it. Nowhere in the test host.
    @ObservationIgnored var onDeleted: ((UUID) -> Void)?

    /// `closed`: what the archive held with a `closedAt`. Kept past `keepDays`: gone now. With
    /// the flag off (`keepsClosed` false) nothing is purged: a closed session's data stays, unseen.
    init(archive: SessionArchive?, closed: [SavedSession], keepsClosed: Bool, keepDays: Int?,
         livePages: @escaping @MainActor () -> LivePageStore = { .shared }) {
        self.archive = archive
        if !HookServer.isTestHost { onDeleted = { livePages().remove(session: $0) } }
        list = PreviousSessions.ordered(closed)
        if keepsClosed {
            let gone = Set(PreviousSessions.expired(list.compactMap { s in s.closedAt.map { (s.id, $0) } },
                                                    keepDays: keepDays, now: Date()))
            for id in gone { archive?.delete(id); onDeleted?(id) }
            list.removeAll { gone.contains($0.id) }
        }
    }

    /// A session closed with Previous off: deleted as it always was.
    func discard(_ id: UUID) {
        archive?.delete(id)
        onDeleted?(id)
    }

    /// A session closed with Previous on: kept here and on disk.
    func keep(_ closed: AgentSession, at now: Date) {
        var saved = SavedSession(closed)
        saved.closedAt = now
        list = PreviousSessions.ordered(list.filter { $0.id != closed.id } + [saved])
        archive?.save(saved)
    }

    /// A Previous session taken out to be restored, `closedAt` cleared; nil when it isn't here.
    func take(_ id: UUID) -> SavedSession? {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        var saved = list.remove(at: i)
        saved.closedAt = nil
        return saved
    }

    /// Delete for good (after the window's confirmation): out of Previous and the store.
    func deleteForGood(_ id: UUID) {
        list.removeAll { $0.id == id }
        discard(id)
    }
}
