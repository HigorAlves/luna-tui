import Foundation

/// Where a Jira status sits, whatever the project calls it: Jira's own three
/// category keys. Another key, or none, reads as nil.
enum JiraStatusCategory: String, Codable, Sendable {
    case new, indeterminate, done
}

/// One comment on an issue, its body as markdown.
struct JiraComment: Equatable, Sendable {
    /// The author's display name; "someone" when Jira leaves it out.
    var author: String
    var authorId: String?
    var text: String
    /// Jira's stamp, as it wrote it.
    var created: String
}

/// An issue as Luna reads it, the machine's shape: the description and the
/// comments as markdown. Held in memory while shown, never stored; a board
/// ticket keeps only its `JiraLink`.
struct JiraIssue: Identifiable, Equatable, Sendable {
    var key: String
    /// The issue's page on the site, `https://acme.atlassian.net/browse/PLAT-412`.
    var url: String
    var summary: String
    var description: String
    var status: String?
    var statusCategory: JiraStatusCategory?
    var issueType: String?
    var priority: String?
    /// `YYYY-MM-DD`, as Jira keeps it.
    var dueAt: String?
    var labels: [String] = []
    /// Jira's `updated` stamp, so a read can tell an issue that moved since the last.
    var updated: String?
    /// Oldest first.
    var comments: [JiraComment] = []
    /// The Luna machine's: the site it is on ("acme.atlassian.net"), since a
    /// key can be on two. Nil for what Luna reads itself, from its one site.
    var site: String? = nil
    /// Its description and comments came with it: a row of the machine's lists brings neither.
    var isWhole = true
    /// The open ticket linked to it, as the machine says.
    var ticketId: UUID? = nil
    /// Why an action can't be done now (`comment`, `transition`, `import`), in the machine's words.
    var off: [String: String] = [:]

    var id: String { site.map { "\($0)/\(key)" } ?? key }
    /// PLAT, from PLAT-412: a key is its project's key and a number.
    var projectKey: String { JiraKey.project(of: key) ?? "" }
}

/// Who the token belongs to, from `myself`. Its time zone is the one a due
/// date's day ends in.
struct JiraAccount: Codable, Equatable, Sendable {
    var accountId: String
    var displayName: String
    var email: String?
    /// IANA, `America/Sao_Paulo`; nil when Jira leaves it out.
    var timeZone: String?
}

/// Jira's keys, the machine's rules: PLAT-412 is a project key, a dash and a number.
enum JiraKey {
    /// A key as a whole: `PLAT-412`, never `plat-412` or `PLAT`.
    static func isValid(_ key: String) -> Bool {
        key.wholeMatch(of: /[A-Z][A-Z0-9_]+-\d+/) != nil
    }

    /// A project's key as a whole: `PLAT`.
    static func isProjectKey(_ key: String) -> Bool {
        key.wholeMatch(of: /[A-Z][A-Z0-9_]+/) != nil
    }

    /// PLAT, from PLAT-412.
    static func project(of key: String) -> String? {
        guard isValid(key), let dash = key.lastIndex(of: "-") else { return nil }
        return String(key[..<dash])
    }
}
