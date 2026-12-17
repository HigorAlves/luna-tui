import Foundation

/// `settings/jira`'s values as Luna edits them: the sites of the automatic sends (each project's own Jira is
/// in its settings). Kept as they came, so what this build doesn't know is sent back as it was. Pure.
public struct JiraMapping: Equatable, Sendable {
    public private(set) var values: [String: WireValue]
    public init(values: [String: WireValue]) { self.values = values }

    /// The site (and for action items the project) an automatic send names; nil for none.
    public func target(_ use: Use) -> (site: String?, project: String?) {
        guard case .object(let o)? = values[use.rawValue] else { return (nil, nil) }
        return (o["site"]?.string, o["project"]?.string)
    }

    public func setting(_ use: Use, site: String?, project: String? = nil) -> JiraMapping {
        var next = self
        next.values[use.rawValue] = .object([("site", site), ("project", use == .actionItems ? project : nil)]
            .reduce(into: [:]) { if let value = $1.1, !value.isEmpty { $0[$1.0] = .string(value) } })
        return next
    }

    /// What Luna's machine sends to Jira by itself.
    public enum Use: String, CaseIterable, Sendable {
        /// The search an incident makes.
        case incidents
        /// A postmortem's action items.
        case actionItems
    }

    /// An edit refused because the area changed (409 `stale_rev`): made on `base`, the machine now has
    /// `current`. Nil when what it changes was changed there too: a person decides.
    public static func rebase(_ edit: JiraMapping, madeOn base: JiraMapping, onto current: JiraMapping) -> JiraMapping? {
        var next = current
        for name in changed(edit, base) {
            guard current.values[name] == base.values[name] else { return nil }
            next.values[name] = edit.values[name]
        }
        return next
    }

    /// The same edit over whatever the machine has, as the person asked.
    public static func over(_ edit: JiraMapping, madeOn base: JiraMapping, _ current: JiraMapping) -> JiraMapping {
        var next = current
        for name in changed(edit, base) { next.values[name] = edit.values[name] }
        return next
    }

    /// What an edit sends: only what changed, as a JSON merge patch (RFC 7396): null for any member that goes.
    /// `""` is the person's own "nothing", not a removal.
    public static func patch(from base: JiraMapping, to edit: JiraMapping) -> [String: WireValue] {
        func merge(_ was: [String: WireValue], _ now: [String: WireValue]) -> [String: WireValue] {
            var out: [String: WireValue] = [:]
            for (name, value) in now where was[name] != value {
                if case .object(let new) = value, case .object(let old)? = was[name] { out[name] = .object(merge(old, new)) } else { out[name] = value }
            }
            for name in was.keys where now[name] == nil { out[name] = .null }
            return out
        }
        return merge(base.values, edit.values)
    }

    /// The members an edit changed from its base.
    private static func changed(_ edit: JiraMapping, _ base: JiraMapping) -> Set<String> {
        Set(edit.values.keys).union(base.values.keys).filter { edit.values[$0] != base.values[$0] }
    }
}
