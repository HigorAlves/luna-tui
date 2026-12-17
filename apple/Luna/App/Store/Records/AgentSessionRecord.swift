import Foundation
import SwiftData

/// One session Luna ran, as its JSON (`SavedSession`): the thread, the
/// agent's own id to resume it, the choices it ran with. A payload, as the
/// board's records are, so a session gains fields while CloudKit's schema
/// only adds. The newer `updatedAt` wins.
///
/// CloudKit's rules: every property defaulted, nothing unique.
@Model
final class AgentSessionRecord {
    var id: UUID = UUID()
    var payload: Data = Data()
    var updatedAt: Date = Date.distantPast

    init(id: UUID = UUID(), payload: Data = Data(), updatedAt: Date = .distantPast) {
        self.id = id
        self.payload = payload
        self.updatedAt = updatedAt
    }
}
