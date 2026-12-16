import Foundation

/// Whether a project's ticket runs get a worktree of their own (Settings →
/// Board → the project): always, only when another run of the project is
/// working (the default), or never.
enum RunWorktree: String, Codable, CaseIterable, Sendable {
    case always, whenBusy, never

    static let `default` = RunWorktree.whenBusy

    var label: String {
        switch self {
        case .always: "Always"
        case .whenBusy: "When another run is working"
        case .never: "Never"
        }
    }
}

/// Where a ticket's run works (Labs: Session tools), pure: the project's
/// folder as before, or a new worktree beside the repository, as Git's agents
/// get (`<repo>-worktrees/<ticket-key>-<slug>`, branch `luna/<key>-<slug>`, or
/// the issue's when the ticket is linked to Jira; `-2`, `-3` on a clash).
/// Made at Start, from the user's click, with `ComposerGit`'s worktree command;
/// never in the test host, direct build only.
enum RunFolder {
    struct Worktree: Equatable, Sendable {
        let repo: URL
        let folder: URL
        let branch: String

        var name: String { folder.lastPathComponent }
        /// `git worktree add -b <branch> -- <folder>`, from the repository's HEAD.
        var args: [String] { ComposerGit.worktreeArgs(repo, branch: branch, destination: folder, base: nil) }
    }

    enum Place: Equatable, Sendable {
        case project(URL)
        case worktree(Worktree)
    }

    /// The flag on, the direct build, and never the test host.
    static func enabled(flag: Bool, testHost: Bool, direct: Bool) -> Bool { flag && !testHost && direct }

    static func usesWorktree(_ setting: RunWorktree, busy: Bool) -> Bool {
        switch setting {
        case .always: true
        case .whenBusy: busy
        case .never: false
        }
    }

    /// "luna-42-tighten-the-hook-state": the ticket's key (its id's first
    /// eight with none) and its title's words, 48 characters at most.
    static func slug(key: String?, task: BoardTask) -> String {
        let lead = key ?? String(task.id.uuidString.lowercased().prefix(8))
        let words = "\(lead) \(task.title)".lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        var cut = String(words.prefix(48))
        while cut.hasSuffix("-") { cut.removeLast() }
        return cut.isEmpty ? "work" : cut
    }

    /// The worktree a run would get: the first of the name, `-2`, `-3`… whose
    /// folder isn't there and whose branch isn't taken.
    static func worktree(repo: URL, key: String?, task: BoardTask, jiraPattern: String?,
                         branches: [String], exists: (URL) -> Bool) -> Worktree {
        let name = slug(key: key, task: task)
        let jira = jiraPattern.flatMap { JiraBranch.name(for: task, pattern: $0) }
        let branch = jira ?? "luna/\(name)"
        let parent = repo.deletingLastPathComponent().appendingPathComponent("\(repo.lastPathComponent)-worktrees")
        var n = 1
        while true {
            let suffix = n == 1 ? "" : "-\(n)"
            let folder = parent.appendingPathComponent(name + suffix)
            let b = branch + suffix
            if !exists(folder) && !branches.contains(b) { return Worktree(repo: repo, folder: folder, branch: b) }
            n += 1
        }
    }

    /// The folder Start's line names: nil for the project's own, which says nothing as before.
    static func line(_ place: Place) -> String? {
        guard case .worktree(let w) = place else { return nil }
        return "\(w.folder.deletingLastPathComponent().lastPathComponent)/\(w.name)"
    }

    static func place(_ place: Place) -> URL {
        switch place {
        case .project(let url): url
        case .worktree(let w): w.folder
        }
    }
}
