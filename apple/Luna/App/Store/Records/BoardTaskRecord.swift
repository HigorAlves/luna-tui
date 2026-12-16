import Foundation
import SwiftData

/// One task on the board, as its JSON (`BoardTask`). A payload rather than a
/// column per field: CloudKit's schema only ever grows, and a task gains
/// fields as the board does, so the shape lives in the value and the record
/// stays the same. Two Macs editing one task: the newer `updatedAt` wins.
///
/// CloudKit's rules: every property defaulted, nothing unique.
@Model
final class BoardTaskRecord {
    var id: UUID = UUID()
    var payload: Data = Data()
    var updatedAt: Date = Date.distantPast

    init(id: UUID = UUID(), payload: Data = Data(), updatedAt: Date = .distantPast) {
        self.id = id
        self.payload = payload
        self.updatedAt = updatedAt
    }
}
