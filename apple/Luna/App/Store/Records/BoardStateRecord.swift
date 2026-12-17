import Foundation
import SwiftData

/// The board without its tasks: columns, projects, labels, templates,
/// recurrences, the user's harnesses, the view and settings (`Board`, tasks
/// emptied), as JSON. One per board; should two Macs each make one before
/// they sync, the newer wins and the other is removed.
///
/// A project's folder is not in here: a path on one Mac means nothing on
/// another (`ProjectFolders`). CloudKit's rules: every property defaulted, nothing unique.
@Model
final class BoardStateRecord {
    var id: UUID = UUID()
    var payload: Data = Data()
    var updatedAt: Date = Date.distantPast

    init(id: UUID = UUID(), payload: Data = Data(), updatedAt: Date = .distantPast) {
        self.id = id
        self.payload = payload
        self.updatedAt = updatedAt
    }
}
