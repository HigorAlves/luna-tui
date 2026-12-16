import Foundation

/// A GitHub host, written one way: github.com, or an Enterprise Server's name.
enum GitHubHost {
    nonisolated static let dotCom = "github.com"

    nonisolated static func normalize(_ raw: String) -> String {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = h.range(of: "://") { h = String(h[scheme.upperBound...]) }
        if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
        if let at = h.lastIndex(of: "@") { h = String(h[h.index(after: at)...]) }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        if h == "api.github.com" || h.isEmpty { return dotCom }
        return h
    }

    nonisolated static func isDotCom(_ host: String) -> Bool { normalize(host) == dotCom }
}

/// A repository on a host, as a remote or a pull request's link names it.
struct GitHubRepoRef: Hashable, Sendable {
    let host: String
    let owner: String
    let name: String

    init(host: String, owner: String, name: String) {
        self.host = GitHubHost.normalize(host); self.owner = owner; self.name = name
    }

    var nameWithOwner: String { "\(owner)/\(name)" }
    /// "github.com/acme-corp/luna-tui", lowercased.
    var key: String { "\(host)/\(owner)/\(name)".lowercased() }

    /// A remote's url, ssh (`git@host:o/r.git`, `ssh://git@host:22/o/r`) or https.
    nonisolated static func parse(remote raw: String) -> GitHubRepoRef? {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.hasSuffix("/") { url.removeLast() }
        if url.hasSuffix(".git") { url.removeLast(4) }
        let host: String, path: String
        if let scheme = url.range(of: "://") {
            let rest = url[scheme.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            var authority = String(rest[..<slash])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            if let colon = authority.firstIndex(of: ":") { authority = String(authority[..<colon]) }
            host = authority; path = String(rest[rest.index(after: slash)...])
        } else if let colon = url.firstIndex(of: ":"), !url.hasPrefix("/") {
            var authority = String(url[..<colon])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            host = authority; path = String(url[url.index(after: colon)...])
        } else {
            return nil
        }
        let parts = path.split(separator: "/")
        guard !host.isEmpty, parts.count >= 2 else { return nil }
        return GitHubRepoRef(host: host, owner: String(parts[parts.count - 2]), name: String(parts[parts.count - 1]))
    }

    /// A pull request's repository, on the host its link is on.
    nonisolated static func of(_ pr: GitHubPullRequest) -> GitHubRepoRef {
        let parts = pr.repository.split(separator: "/")
        return GitHubRepoRef(host: pr.url.host ?? GitHubHost.dotCom,
                             owner: parts.first.map(String.init) ?? pr.repository,
                             name: parts.count > 1 ? String(parts[1]) : pr.repository)
    }

    /// The repository a folder is checked out from: its origin, else
    /// upstream, else any remote. Walks up to the checkout, and reads a
    /// worktree's repository's config. Only `.git` files are read.
    nonisolated static func origin(of folder: URL, fm: FileManager = .default) -> GitHubRepoRef? {
        guard let config = configURL(of: folder, fm: fm),
              let text = try? String(contentsOf: config, encoding: .utf8) else { return nil }
        return RepoDiscovery.remoteURLs(config: text).lazy.compactMap { parse(remote: $0.url) }.first
    }

    nonisolated static func configURL(of folder: URL, fm: FileManager = .default) -> URL? {
        var dir = folder.standardizedFileURL
        for _ in 0..<12 {
            let dotGit = dir.appending(path: ".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                if isDir.boolValue { return dotGit.appending(path: "config") }
                // A worktree: "gitdir: <repo>/.git/worktrees/<name>", whose commondir is the repository's .git.
                guard let line = try? String(contentsOf: dotGit, encoding: .utf8),
                      let range = line.range(of: "gitdir:") else { return nil }
                let raw = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                let gitdir = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : dir.appending(path: raw)
                let common = (try? String(contentsOf: gitdir.appending(path: "commondir"), encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let base = common.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : gitdir.appending(path: $0) } ?? gitdir
                return base.appending(path: "config").standardizedFileURL
            }
            let up = dir.deletingLastPathComponent()
            if up.path == dir.path { return nil }
            dir = up
        }
        return nil
    }
}
