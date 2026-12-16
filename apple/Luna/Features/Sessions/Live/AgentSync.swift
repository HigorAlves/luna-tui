import Foundation

/// One home for skills (Labs: Session tools, direct build): each skill in
/// `~/.agents/skills/<s>` linked into every CLI's own skills folder
/// (`~/.claude/skills/<s>`, `~/.codex/skills/<s>`), so one copy serves them
/// all. Link and Unlink are the user's click on a plan they saw: nothing is
/// written if a planned place was taken meanwhile, a real folder or another
/// link is never replaced (it is reported), the record of the links Luna
/// made is backed up (dated) before it changes, and Unlink removes only
/// links Luna made that still point where it made them. The folders are
/// injectable: the test host only ever uses temp folders.
struct AgentSync {
    var home: URL
    /// Where the links Luna made are kept (Application Support/Luna/skill-links.json).
    var record: URL

    var source: URL { home.appendingPathComponent(".agents/skills") }
    var targets: [(name: String, dir: URL)] {
        [("Claude Code", home.appendingPathComponent(".claude/skills")), ("Codex", home.appendingPathComponent(".codex/skills"))]
    }

    /// This Mac's, or nil in the test host.
    static var live: AgentSync? {
        guard !HookServer.isTestHost else { return nil }
        return AgentSync(home: FileManager.default.homeDirectoryForCurrentUser,
                         record: HookServer.supportDir.appendingPathComponent("skill-links.json"))
    }

    struct Step: Equatable, Identifiable {
        enum Kind: Equatable { case link, linked, realFolder, otherLink, file }
        let skill: String
        let cli: String
        let path: URL
        let kind: Kind
        var id: String { path.path }

        /// As the plan shows it, with the home folder as "~".
        func line(home: URL) -> String {
            let p = AgentSync.tilde(path, home: home)
            switch kind {
            case .link: return "+ \(p) → ~/.agents/skills/\(skill)"
            case .linked: return "= \(p): already linked"
            case .realFolder: return "! \(p): a folder of its own, left as it is"
            case .otherLink: return "! \(p): links somewhere else, left as it is"
            case .file: return "! \(p): a file, left as it is"
            }
        }
    }

    enum Problem: LocalizedError, Equatable {
        case changedSinceShown, noSkills
        var errorDescription: String? {
            switch self {
            case .changedSinceShown: "A skills folder changed since the plan was shown. Nothing was linked; look again."
            case .noSkills: "~/.agents/skills has no skills to link."
            }
        }
    }

    static func tilde(_ url: URL, home: URL) -> String {
        url.path.hasPrefix(home.path + "/") ? "~" + url.path.dropFirst(home.path.count) : url.path
    }

    private var fm: FileManager { .default }

    /// The skills in the one home: its folders (a link to a folder counts).
    var skills: [String] {
        ((try? fm.contentsOfDirectory(atPath: source.path)) ?? []).filter { name in
            var dir: ObjCBool = false
            return !name.hasPrefix(".") && fm.fileExists(atPath: source.appendingPathComponent(name).path, isDirectory: &dir) && dir.boolValue
        }.sorted()
    }

    private func linkTarget(_ url: URL) -> String? { try? fm.destinationOfSymbolicLink(atPath: url.path) }

    /// What Link would do, skill by skill and CLI by CLI.
    func plan() -> [Step] {
        skills.flatMap { skill in
            targets.map { cli in
                let place = cli.dir.appendingPathComponent(skill)
                let want = source.appendingPathComponent(skill).path
                if let to = linkTarget(place) {
                    return Step(skill: skill, cli: cli.name, path: place, kind: to == want ? .linked : .otherLink)
                }
                var dir: ObjCBool = false
                if fm.fileExists(atPath: place.path, isDirectory: &dir) {
                    return Step(skill: skill, cli: cli.name, path: place, kind: dir.boolValue ? .realFolder : .file)
                }
                return Step(skill: skill, cli: cli.name, path: place, kind: .link)
            }
        }
    }

    /// The links Luna made, as recorded.
    var made: [String] {
        (try? JSONDecoder().decode([String].self, from: Data(contentsOf: record))) ?? []
    }

    private func save(_ links: [String], now: Date) throws {
        try fm.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: record.path) {
            var backup = ConfigEdit.backupURL(for: record, now: now)
            var n = 2
            while fm.fileExists(atPath: backup.path) { backup = ConfigEdit.backupURL(for: record, now: now).appendingPathExtension("\(n)"); n += 1 }
            try fm.copyItem(at: record, to: backup)
        }
        try JSONEncoder().encode(links.sorted()).write(to: record, options: .atomic)
    }

    /// Link, the click on `shown`: refused whole if any place it would link was taken since.
    func link(_ shown: [Step], now: Date = Date()) throws {
        let links = shown.filter { $0.kind == .link }
        guard !links.isEmpty else { return }
        let current = plan()
        for step in links where !current.contains(step) { throw Problem.changedSinceShown }
        var made = Set(self.made)
        for step in links {
            try fm.createDirectory(at: step.path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: step.path, withDestinationURL: source.appendingPathComponent(step.skill))
            made.insert(step.path.path)
        }
        try save(Array(made), now: now)
    }

    /// Unlink, to show first: the links Luna made that are still its own.
    func unlinkPlan() -> [URL] {
        made.map { URL(fileURLWithPath: $0) }.filter { url in
            linkTarget(url) == source.appendingPathComponent(url.lastPathComponent).path
        }
    }

    /// Unlink, the click: removes only those; a link changed since is left (and forgotten).
    func unlink(now: Date = Date()) throws {
        for url in unlinkPlan() { try fm.removeItem(at: url) }
        try save([], now: now)
    }
}
