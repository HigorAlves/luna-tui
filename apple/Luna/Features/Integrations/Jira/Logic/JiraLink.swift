import Foundation

/// The one Jira issue a board ticket carries, as the machine's card last said it. Part of the
/// ticket's JSON payload (`BoardTask.jira`), so it travels with the ticket; every field is read
/// with a default, and what an older Luna wrote beside these (its own sync's history) is left unread.
struct JiraLink: Codable, Equatable, Sendable {
    var key: String
    var url: String
    var issueType: String? = nil
    var status: String? = nil
    var priority: String? = nil
    /// `YYYY-MM-DD`: the day ends at 23:59:59 UTC.
    var dueAt: String? = nil

    init(key: String, url: String, issueType: String? = nil, status: String? = nil, priority: String? = nil, dueAt: String? = nil) {
        self.key = key; self.url = url; self.issueType = issueType; self.status = status
        self.priority = priority; self.dueAt = dueAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        issueType = try c.decodeIfPresent(String.self, forKey: .issueType)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        priority = try c.decodeIfPresent(String.self, forKey: .priority)
        dueAt = try c.decodeIfPresent(String.self, forKey: .dueAt)
    }

    /// The site the issue is on, from its page: "acme.atlassian.net".
    var site: String? { URL(string: url)?.host()?.lowercased() }

    /// Whether the link is to that issue: its key, and its site when the issue names one.
    func isTo(_ issue: JiraIssue) -> Bool { key == issue.key && (issue.site == nil || issue.site == site) }

    /// 23:59:59 on `YYYY-MM-DD` in an IANA zone (UTC when none or unknown),
    /// by the zone's own calendar so a day the clocks change still ends at
    /// 23:59:59 local; a full date-time is read as it is; nil when unreadable.
    nonisolated static func endOfDay(_ due: String, timeZone: String?) -> Date? {
        guard let m = due.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/) else { return date(due) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: Int(m.output.1), month: Int(m.output.2), day: Int(m.output.3),
                                                  hour: 23, minute: 59, second: 59))
    }

    /// A date-time as Jira writes it: `2026-11-01T00:00:00Z`, `…000+0000`, `…+00:00`.
    nonisolated static func date(_ text: String) -> Date? {
        if let d = WireJSON.date(text) { return d }
        // ISO 8601's parser wants the offset's colon; Jira often leaves it out.
        let fixed = text.replacing(/([+-]\d{2})(\d{2})$/) { "\($0.output.1):\($0.output.2)" }
        if let d = WireJSON.date(fixed) { return d }
        let formats = ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXX", "yyyy-MM-dd'T'HH:mm:ssXX"]
        for format in formats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        return nil
    }
}
