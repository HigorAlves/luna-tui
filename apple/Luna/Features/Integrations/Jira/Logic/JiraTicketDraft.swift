import Foundation

/// What a ticket made from an issue gets, before it is made: the Create
/// ticket sheet shows and edits it; intake makes it as it is.
///
/// Jira → board: the summary is the title; the description without its tick
/// boxes is the brief, and the tick boxes are the acceptance criteria (ticked
/// stays ticked); priority by `priority(_:)`; the due day ends 23:59:59 in the
/// account's time zone; the labels as they are; the type by `kind(_:)`; the
/// board project the issue's Jira project is set up for.
struct JiraTicketDraft: Equatable, Sendable {
    var title: String
    var brief: String
    var acceptance: [BoardCheck]
    var priority: BoardPriority
    var due: Date?
    var labels: [String]
    var kind: BoardTaskKind
    var project: UUID?
    /// Jira gives none; the sheet's Estimate chip sets it.
    var estimate: Int? = nil
    /// What was kept from the comments' summary; nil when nothing was.
    var context: String? = nil

    init(issue: JiraIssue, project: UUID?, timeZone: String?) {
        let criteria = JiraInbox.criteria(issue.description)
        title = issue.summary
        brief = criteria.body
        acceptance = criteria.checks.map { BoardCheck(text: $0.text, done: $0.done) }
        priority = Self.priority(issue.priority)
        due = issue.dueAt.flatMap { JiraLink.endOfDay($0, timeZone: timeZone) }
        var seen = Set<String>()
        labels = issue.labels.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        kind = Self.kind(issue.issueType)
        self.project = project
    }

    /// The brief as the ticket gets it: the kept context as its last section.
    var fullBrief: String { JiraCommentDigest.appending(context, to: brief) }

    /// Jira's priority on the board's five: Highest (and Blocker, Critical) is
    /// Urgent; High (Major) High; Medium (Normal) Medium; Low (Minor), and
    /// Lowest (Trivial) too, Low, the board having nothing below it; any other
    /// name, or none, No priority.
    nonisolated static func priority(_ jira: String?) -> BoardPriority {
        switch (jira ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "highest", "blocker", "critical", "urgent": .urgent
        case "high", "major": .high
        case "medium", "normal": .medium
        case "low", "minor", "lowest", "trivial": .low
        default: .none
        }
    }

    /// Jira's type on the board's: a bug (defect, incident) is a Bug; a story,
    /// feature, improvement or epic a Feature; a spike Research; documentation
    /// Docs; a chore Chore; a task, a sub-task or anything else a Task.
    nonisolated static func kind(_ type: String?) -> BoardTaskKind {
        let t = (type ?? "").lowercased()
        if t.contains("bug") || t.contains("defect") || t.contains("incident") { return .bug }
        if t.contains("story") || t.contains("feature") || t.contains("improvement") || t.contains("epic") { return .feature }
        if t.contains("spike") || t.contains("research") { return .research }
        if t.contains("doc") { return .docs }
        if t.contains("chore") || t.contains("maintenance") { return .chore }
        return .task
    }
}
