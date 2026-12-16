import Foundation

/// What a session wrote into the ticket it holds (`task_update`), by what each
/// field said before it first did: kept with the run, on this Mac, to show
/// beside what it made of it. The machine keeps which fields are a session's
/// (`editedBySession`), wherever it was.
struct SessionEdits: Codable, Equatable, Sendable {
    var title: String? = nil
    var description: String? = nil
    var criteria: [String]? = nil

    var isEmpty: Bool { self == SessionEdits() }

    /// Notes a field's words from before, once.
    mutating func note(title old: String, _ new: String) { if old != new, title == nil { title = old } }
    mutating func note(description old: String, _ new: String) { if old != new, description == nil { description = old } }
    mutating func note(criteria old: [String], _ new: [String]) { if old != new, criteria == nil { criteria = old } }
}
