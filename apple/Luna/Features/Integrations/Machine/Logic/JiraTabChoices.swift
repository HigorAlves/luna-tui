import Foundation
import LunaMachine

// MARK: - JiraTabChoices
// What a project's Jira tab offers: the sites connected on the Harness, the
// picked site's projects, the project's statuses, and the other projects on the
// same Jira project. A value saved before that the Harness doesn't list stays,
// named as such: a pick never clears what a person typed. Pure.

enum JiraTabChoices {
    struct Choice: Equatable, Hashable, Sendable {
        let value: String
        let label: String
        /// False for a saved value the Harness doesn't list.
        let known: Bool
    }

    static func sites(_ sites: [String], saved: String?) -> [Choice] {
        keeping(saved, in: sites.map { Choice(value: $0, label: $0, known: true) })
    }

    /// The picked site's projects, by key.
    static func projects(_ projects: [MachineJiraProject], site: String?, saved: String?) -> [Choice] {
        let listed = projects.filter { $0.site == site }.sorted { $0.key < $1.key }.map { Choice(value: $0.key, label: "\($0.key) — \($0.name)", known: true) }
        return keeping(saved, in: listed)
    }

    static func statuses(_ statuses: [MachineJiraStatusName], saved: String?) -> [Choice] {
        var seen = Set<String>()
        let listed = statuses.filter { seen.insert($0.name).inserted }.map { Choice(value: $0.name, label: $0.name, known: true) }
        return keeping(saved, in: listed)
    }

    /// The intake JQL a picked project fills in; nil leaves the JQL as it is (one is already written, or nothing was picked).
    static func jql(afterPicking key: String?, current: String?) -> String? {
        guard let key, !key.isEmpty, (current ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return "project = \(key)"
    }

    /// The other projects whose settings name the same site and Jira project: one set of tickets across repos.
    /// `names` maps a repo ("github.com/owner/name") to its project's name; a repo with none shows by its own name.
    static func alsoUsedBy(_ maps: [MachineJiraRepoMap], repo: String, site: String?, project: String?, names: [String: String]) -> [String] {
        guard let site, let project, !site.isEmpty, !project.isEmpty else { return [] }
        return maps
            .filter { $0.repo != repo && $0.site == site && $0.project?.caseInsensitiveCompare(project) == .orderedSame }
            .map { names[$0.repo] ?? String($0.repo.split(separator: "/").last ?? Substring($0.repo)) }
    }

    private static func keeping(_ saved: String?, in listed: [Choice]) -> [Choice] {
        guard let saved, !saved.isEmpty, !listed.contains(where: { $0.value == saved }) else { return listed }
        return listed + [Choice(value: saved, label: "\(saved) · not found on the Harness", known: false)]
    }
}
