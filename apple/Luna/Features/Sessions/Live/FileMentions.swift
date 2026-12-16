import Foundation
import LunaRuntime

/// `@` file mentions in the composer, PandaCode's way (file-mentions.ts):
/// `@` at the start or after a space or `([{`, never inside an email; the
/// project's files as git lists them (ignored ones left out, untracked in),
/// folders too; ranked by name before path; inserted as text, which the
/// agent reads. The list is read on the keystroke, never watched.
enum FileMentions {
    static let limit = 40

    /// The text after an open `@` on the draft's last line, or nil.
    static func query(in draft: String) -> String? {
        let line = draft.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard let at = line.lastIndex(of: "@") else { return nil }
        if at != line.startIndex {
            let before = line[line.index(before: at)]
            guard before.isWhitespace || "([{".contains(before) else { return nil }
        }
        let rest = line[line.index(after: at)...]
        guard !rest.contains(where: \.isWhitespace) else { return nil }
        return String(rest)
    }

    /// Exact name › name prefix › name inside › path inside; 40 at most.
    static func rank(_ paths: [String], query: String) -> [String] {
        let q = query.lowercased()
        guard !q.isEmpty else { return Array(paths.prefix(limit)) }
        func name(_ p: String) -> String { (p.hasSuffix("/") ? String(p.dropLast()) : p).split(separator: "/").last.map { $0.lowercased() } ?? "" }
        var tiers: [[String]] = [[], [], [], []]
        for p in paths {
            let n = name(p)
            if n == q { tiers[0].append(p) }
            else if n.hasPrefix(q) { tiers[1].append(p) }
            else if n.contains(q) { tiers[2].append(p) }
            else if p.lowercased().contains(q) { tiers[3].append(p) }
        }
        return Array(tiers.flatMap { $0.sorted { $0.count < $1.count } }.prefix(limit))
    }

    /// How many of the ranked paths lead with a name the query starts: the
    /// files `@` keeps ahead of tickets and threads (`SessionMentions.arrange`).
    static func leading(_ ranked: [String], query: String) -> Int {
        let q = query.lowercased()
        guard !q.isEmpty else { return 0 }
        return ranked.prefix { p in
            let bare = p.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let name = (bare.hasSuffix("/") ? String(bare.dropLast()) : bare).split(separator: "/").last.map { $0.lowercased() } ?? ""
            return name.hasPrefix(q)
        }.count
    }

    /// The files and the folders they sit in, a folder ending in "/".
    static func withFolders(_ files: [String]) -> [String] {
        var folders = Set<String>()
        for f in files {
            var parts = f.split(separator: "/").dropLast()
            while !parts.isEmpty { folders.insert(parts.joined(separator: "/") + "/"); parts = parts.dropLast() }
        }
        return (Array(folders) + files).sorted()
    }

    /// As it goes into the draft: quoted when it has a space or quote in it.
    static func inserted(_ path: String) -> String {
        guard path.contains(where: { $0.isWhitespace || $0 == "\"" }) else { return path }
        return "\"" + path.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func listArgs(_ folder: URL) -> [String] { ["-C", folder.path, "ls-files", "-co", "--exclude-standard"] }

    /// The project's files, read off the main thread; never in the test host.
    static func list(_ folder: URL) async -> [String] {
        guard !HookServer.isTestHost else { return [] }
        if let out = await LoginShell.run(ComposerGit.git, listArgs(folder), path: nil, timeout: 10), out.exitCode == 0 {
            return withFolders(Array(out.stdout.split(whereSeparator: \.isNewline).map(String.init).prefix(20000)))
        }
        // Not a repository: a walk, capped, skipping what is hidden or built.
        return await Task.detached(priority: .utility) {
            var found: [String] = []
            let skip: Set<String> = ["node_modules", ".build", "build", "DerivedData", "dist", ".git"]
            let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            while let url = walker?.nextObject() as? URL, found.count < 5000 {
                if skip.contains(url.lastPathComponent) { walker?.skipDescendants(); continue }
                let dir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                let rel = String(url.path.dropFirst(folder.path.count + 1))
                found.append(dir ? rel + "/" : rel)
            }
            return found.sorted()
        }.value
    }
}

extension FileMentions {
    /// The open `@query` on the draft's last line replaced by `text`, then a space.
    static func replacing(in draft: String, with text: String) -> String {
        var lines = draft.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var last = lines[lines.count - 1]
        if let at = last.lastIndex(of: "@") { last = String(last[..<at]) }
        lines[lines.count - 1] = last + text + " "
        return lines.joined(separator: "\n")
    }
}

/// An open issue or pull request in `@`, PandaCode's way (github.ts):
/// inserted as `#123`; on send the message says what each one is.
struct GitHubRef: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable { case issue, pull }
    let number: Int
    let title: String
    let kind: Kind
    var id: Int { number }

    static func listArgs(_ kind: Kind) -> [String] {
        [kind == .issue ? "issue" : "pr", "list", "--state", "open", "--limit", "50", "--json", "number,title,state"]
    }

    static func list(fromJSON json: String, kind: Kind) -> [GitHubRef] {
        ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []).compactMap { o in
            guard let n = o["number"] as? Int, let title = o["title"] as? String else { return nil }
            return GitHubRef(number: n, title: title, kind: kind)
        }
    }

    /// A number matches by its digits first; words match the title. Ten at most.
    static func rank(_ refs: [GitHubRef], query: String) -> [GitHubRef] {
        let q = query.hasPrefix("#") ? String(query.dropFirst()) : query
        guard !q.isEmpty else { return Array(refs.prefix(10)) }
        if q.allSatisfy(\.isNumber) {
            return Array(refs.filter { String($0.number).hasPrefix(q) }.sorted { String($0.number).count < String($1.number).count }.prefix(10))
        }
        return Array(refs.filter { $0.title.localizedCaseInsensitiveContains(q) }.prefix(10))
    }

    /// The open issues and pull requests, when gh can read the repository.
    static func load(_ folder: URL) async -> [GitHubRef] {
        guard !HookServer.isTestHost else { return [] }
        #if !APPSTORE
        if let served = await MachinePulls.shared.repo(of: folder) { return await MachinePulls.shared.refs(served, query: "") }
        #endif
        async let issues = try? ComposerGit.run(listArgs(.issue), gh: true, in: folder)
        async let pulls = try? ComposerGit.run(listArgs(.pull), gh: true, in: folder)
        return list(fromJSON: await issues ?? "[]", kind: .issue) + list(fromJSON: await pulls ?? "[]", kind: .pull)
    }

    /// What was typed, searched by the machine, which lists twenty of each: nothing while `gh` lists them.
    static func search(_ query: String, _ folder: URL) async -> [GitHubRef] {
        #if APPSTORE
        return []
        #else
        guard !HookServer.isTestHost, let served = await MachinePulls.shared.repo(of: folder) else { return [] }
        return await MachinePulls.shared.refs(served, query: query)
        #endif
    }

    /// What the message's `#N` are, for the agent: a line each it knows of.
    static func context(for text: String, refs: [GitHubRef], repository: URL?) -> String {
        // `#N` at a word's start: not an anchor in a link, not "C#9".
        let numbers = text.matches(of: /(^|[^\w&])#(\d+)\b/).compactMap { Int($0.output.2) }
        var seen = Set<Int>()
        let lines = numbers.compactMap { n -> String? in
            guard seen.insert(n).inserted, let ref = refs.first(where: { $0.number == n }) else { return nil }
            let link = repository.map { " " + $0.appendingPathComponent(ref.kind == .issue ? "issues" : "pull").appendingPathComponent(String(n)).absoluteString } ?? ""
            return "#\(n) is the \(ref.kind == .issue ? "issue" : "pull request") \"\(ref.title)\":\(link)"
        }
        return lines.isEmpty ? "" : "\n\nGitHub references:\n" + lines.joined(separator: "\n")
    }
}

/// The issues and pull requests the composer last listed, by folder, so the
/// message can say what its `#N` are when it is sent.
@MainActor
final class GitHubMentions {
    static let shared = GitHubMentions()
    private(set) var refs: [String: [GitHubRef]] = [:]
    private(set) var repositories: [String: URL] = [:]

    func set(_ refs: [GitHubRef], repository: URL?, for folder: URL) {
        self.refs[folder.path] = refs
        repositories[folder.path] = repository
    }

    func context(for text: String, in folder: URL?) -> String {
        guard let folder else { return "" }
        return GitHubRef.context(for: text, refs: refs[folder.path] ?? [], repository: repositories[folder.path])
    }
}
