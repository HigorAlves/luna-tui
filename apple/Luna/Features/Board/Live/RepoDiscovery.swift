import Foundation

/// The repositories on this Mac a new project can be, as luna-tui finds
/// them: one root (~/Developer unless you change it, kept per Mac), each
/// repository directly in it or one level under a group folder. Read when
/// the Open project sheet opens, never watched. Only a folder's name, its
/// remotes, its branch and when it last changed are read; a worktree
/// (`.git` is a file) is skipped.
enum RepoDiscovery {
    struct Repo: Identifiable, Equatable, Sendable {
        var id: String { path }
        let path: String
        let name: String
        /// The group folder it sits under ("projects"), or nil directly in the root.
        let group: String?
        /// "HigorAlves/luna-tui", from origin's URL; nil with no remote.
        let remote: String?
        let branch: String?
        /// When HEAD last moved: its reflog's change, else HEAD's.
        let changed: Date?
        /// Every remote's "owner/name": origin first, then upstream, then the
        /// rest. A fork's checkout has the real repository as upstream.
        var remotes: [String] = []
    }

    static let rootKey = "board.repoRoot"

    /// Where to look on this Mac: the one you picked, else ~/Developer.
    nonisolated static func root(defaults: UserDefaults? = .standard) -> URL {
        if let p = defaults?.string(forKey: rootKey) { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Developer")
    }

    nonisolated static func setRoot(_ url: URL, defaults: UserDefaults? = .standard) {
        defaults?.set(url.standardizedFileURL.path, forKey: rootKey)
    }

    /// Every repository under `root`, newest change first. Off the main thread.
    nonisolated static func scan(_ root: URL, fm: FileManager = .default) -> [Repo] {
        var out: [Repo] = []
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        // In the root, or one or two folders down (~/Developer/work/orchid/app): a repository's own folders are
        // never walked, a worktree is skipped, and nothing deeper is read, so the scan stays quick.
        func walk(_ url: URL, group: String?, depth: Int) {
            for child in children(url) {
                switch kind(child, fm: fm) {
                case .repo: out.append(read(child, group: group, fm: fm))
                case .worktree: continue
                case .folder:
                    guard depth < Self.folderDepth else { continue }
                    walk(child, group: group.map { "\($0)/\(child.lastPathComponent)" } ?? child.lastPathComponent, depth: depth + 1)
                }
            }
        }
        walk(root, group: nil, depth: 0)
        return out.sorted { ($0.changed ?? .distantPast) > ($1.changed ?? .distantPast) }
    }

    /// How many plain folders down a repository may sit: work/orchid/app.
    nonisolated static let folderDepth = 2

    enum Kind: Equatable { case repo, worktree, folder }

    nonisolated static func kind(_ url: URL, fm: FileManager = .default) -> Kind {
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: url.appending(path: ".git").path, isDirectory: &dir) else { return .folder }
        return dir.boolValue ? .repo : .worktree
    }

    nonisolated static func read(_ url: URL, group: String?, fm: FileManager = .default) -> Repo {
        let git = url.appending(path: ".git")
        let head = (try? String(contentsOf: git.appending(path: "HEAD"), encoding: .utf8)) ?? ""
        let config = (try? String(contentsOf: git.appending(path: "config"), encoding: .utf8)) ?? ""
        func modified(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        return Repo(path: url.standardizedFileURL.path, name: url.lastPathComponent, group: group,
                    remote: remote(config: config), branch: branch(head: head),
                    changed: modified(git.appending(path: "logs/HEAD")) ?? modified(git.appending(path: "HEAD")),
                    remotes: remotes(config: config).map(\.repository))
    }

    /// "main" from "ref: refs/heads/main"; nil when detached.
    nonisolated static func branch(head: String) -> String? {
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("ref: refs/heads/") else { return nil }
        return String(line.dropFirst("ref: refs/heads/".count))
    }

    /// "owner/repo" from origin's url, ssh or https; nil with none.
    nonisolated static func remote(config: String) -> String? {
        remotes(config: config).first { $0.name == "origin" }?.repository
    }

    /// Every remote with a url, by name and "owner/repo": origin first, then
    /// upstream, then the others in the config's order.
    nonisolated static func remotes(config: String) -> [(name: String, repository: String)] {
        remoteURLs(config: config).compactMap { r in repository(url: r.url).map { (r.name, $0) } }
    }

    /// Every remote by name and its url as written, ranked as `remotes`:
    /// what GitHub's accounts read a remote's host from.
    nonisolated static func remoteURLs(config: String) -> [(name: String, url: String)] {
        var out: [(name: String, url: String)] = []
        var current: String?
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                current = line.hasPrefix("[remote \"") && line.hasSuffix("\"]")
                    ? String(line.dropFirst("[remote \"".count).dropLast(2)) : nil
                continue
            }
            guard let name = current, line.hasPrefix("url"), let eq = line.firstIndex(of: "="),
                  line[..<eq].trimmingCharacters(in: .whitespaces) == "url",
                  !out.contains(where: { $0.name == name }) else { continue }
            let url = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if !url.isEmpty, repository(url: url) != nil { out.append((name, url)) }
        }
        func rank(_ name: String) -> Int { name == "origin" ? 0 : name == "upstream" ? 1 : 2 }
        return out.enumerated().sorted { (rank($0.element.name), $0.offset) < (rank($1.element.name), $1.offset) }.map(\.element)
    }

    /// "owner/repo" from a remote's url, ssh or https.
    nonisolated static func repository(url raw: String) -> String? {
        var url = raw
        if url.hasSuffix(".git") { url.removeLast(4) }
        if let colon = url.range(of: ":", options: .backwards), !url.contains("://") { url = String(url[colon.upperBound...]) }
        let parts = url.split(separator: "/").suffix(2)
        return parts.count == 2 ? parts.joined(separator: "/") : nil
    }

    /// A row's line: "HigorAlves/luna-tui · main · 2 h ago", "no remote · 2 mo ago".
    nonisolated static func line(_ r: Repo, now: Date = Date()) -> String {
        let source = r.remote ?? (r.branch == nil ? "no remote" : nil)
        return [source, r.branch, r.changed.map { ago($0, now: now) }].compactMap { $0 }.joined(separator: " · ")
    }

    /// "2 h ago", "1 d ago", "3 w ago", "2 mo ago".
    nonisolated static func ago(_ d: Date, now: Date) -> String {
        let m = max(0, Int(now.timeIntervalSince(d) / 60))
        switch m {
        case ..<60: return "\(max(1, m)) min ago"
        case ..<1440: return "\(m / 60) h ago"
        case ..<10080: return "\(m / 1440) d ago"
        case ..<43200: return "\(m / 10080) w ago"
        default: return "\(m / 43200) mo ago"
        }
    }
}
