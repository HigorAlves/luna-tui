import Foundation
import LunaRuntime

/// What the composer's branch menu runs, PandaCode's way (worktrees.ts,
/// workspace.rs, github.rs): switch a branch, add a worktree, push and open
/// a pull request, link one, read the repository. Each only from the user's
/// click, never while the agent works, never in the test host. The board
/// still never writes to the repository; this menu does, on a click.
enum ComposerGit {
    static let git = URL(fileURLWithPath: "/usr/bin/git")

    struct Repository: Equatable {
        let name: String
        let url: URL
        let defaultBranch: String
    }

    // MARK: - The commands (pure)

    static func branchesArgs(_ repo: URL) -> [String] {
        ["-C", repo.path, "for-each-ref", "--format=%(refname:short)", "--sort=-committerdate", "refs/heads/"]
    }

    static func branches(fromOutput out: String) -> [String] {
        out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func currentArgs(_ repo: URL) -> [String] { ["-C", repo.path, "rev-parse", "--abbrev-ref", "HEAD"] }
    static func switchArgs(_ repo: URL, branch: String) -> [String] { ["-C", repo.path, "switch", branch] }
    static func dirtyArgs(_ repo: URL) -> [String] { ["-C", repo.path, "status", "--porcelain"] }

    /// `luna/` and the title's words, as a branch takes them.
    static func branchName(from title: String) -> String {
        let words = title.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return "luna/" + (words.isEmpty ? "work" : String(words.prefix(48)))
    }

    /// `<parent>/<project>-worktrees/<branch with / as ->`.
    static func worktreePath(project: URL, branch: String) -> URL {
        project.deletingLastPathComponent()
            .appendingPathComponent("\(project.lastPathComponent)-worktrees")
            .appendingPathComponent(branch.replacingOccurrences(of: "/", with: "-"))
    }

    static func worktreeArgs(_ repo: URL, branch: String, destination: URL, base: String?) -> [String] {
        ["-C", repo.path, "worktree", "add", "-b", branch, "--", destination.path] + (base.map { [$0] } ?? [])
    }

    /// Why a pull request cannot be opened from here, if it cannot.
    static func pullRequestProblem(dirty: String, branch: String, base: String) -> String? {
        if !dirty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Commit or stash your changes before opening a pull request."
        }
        if branch == base { return "You're on \(base). Switch to a branch first." }
        return nil
    }

    static func pushArgs(_ repo: URL, remote: String, branch: String) -> [String] {
        ["-C", repo.path, "push", "--set-upstream", remote, "\(branch):\(branch)"]
    }

    static func prCreateArgs(title: String, body: String, base: String, head: String) -> [String] {
        ["pr", "create", "--title", title, "--body", body, "--base", base, "--head", head]
    }

    static let repoViewArgs = ["repo", "view", "--json", "nameWithOwner,defaultBranchRef,url"]

    static func repository(fromJSON json: String) -> Repository? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let name = o["nameWithOwner"] as? String, let url = (o["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return Repository(name: name, url: url, defaultBranch: (o["defaultBranchRef"] as? [String: Any])?["name"] as? String ?? "main")
    }

    /// A pull request's number from "42", "#42" or its link.
    static func pullRequestNumber(from text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let n = Int(t.hasPrefix("#") ? String(t.dropFirst()) : t) { return n }
        return t.firstMatch(of: /\/pull\/(\d+)/).flatMap { Int($0.output.1) }
    }

    // MARK: - Running them

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// How long a command may take: a minute, the menu's own commands; past its time the process is killed.
    static let timeout: TimeInterval = 60

    /// What a session's gh says when this Mac's gh isn't signed in: Luna holds no GitHub token, so a session uses
    /// this Mac's `gh` login as a terminal does.
    static let signedOutHint = "gh isn't signed in on this Mac. Sessions use this Mac's gh login: run `gh auth login` in a terminal."

    /// Why a command failed, in a line: gh's own words, or the hint when gh isn't signed in.
    nonisolated static func failure(_ tool: String, code: Int32, stderr: String, ghSignedIn: Bool) -> String {
        if tool == "gh", !ghSignedIn { return signedOutHint }
        let why = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return why.isEmpty ? "\(tool) failed (\(code))." : why
    }

    @discardableResult
    /// `gh` is this Mac's own login, as in a terminal.
    static func run(_ args: [String], gh: Bool = false, in repo: URL, timeout: TimeInterval = ComposerGit.timeout,
                    input: Data? = nil) async throws -> String {
        guard !HookServer.isTestHost else { throw Failure(message: "Not in the test host.") }
        let tool: URL
        var path: String?
        if gh {
            let found = await LoginShell.locate("gh", fallbacks: ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"])
            guard let url = found.url else { throw Failure(message: "GitHub CLI (gh) is not installed.") }
            tool = url; path = found.path
        } else {
            tool = git
        }
        guard let out = await LoginShell.run(tool, args, path: path, timeout: timeout, cwd: repo, input: input) else {
            throw Failure(message: "Couldn't run \(gh ? "gh" : "git").")
        }
        guard out.exitCode == 0 else {
            // Asked only now that gh failed: never polled.
            let signedIn = gh ? await LoginShell.run(tool, ["auth", "status"], path: path, timeout: 10)?.exitCode == 0 : true
            throw Failure(message: Self.failure(gh ? "gh" : "git", code: out.exitCode, stderr: out.stderr, ghSignedIn: signedIn))
        }
        return out.stdout
    }

    static func current(_ repo: URL) async -> String? {
        (try? await run(currentArgs(repo), in: repo)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 }
    }

    static func branches(_ repo: URL) async -> [String] {
        branches(fromOutput: (try? await run(branchesArgs(repo), in: repo)) ?? "")
    }

    static func repository(_ repo: URL) async -> Repository? {
        #if !APPSTORE
        if let served = await MachinePulls.shared.repo(of: repo) { return await MachinePulls.shared.repository(served, folder: repo) }
        #endif
        return (try? await run(repoViewArgs, gh: true, in: repo)).flatMap(repository(fromJSON:))
    }

    /// A pull request's link by its number, once GitHub has it.
    static func pullRequestLink(_ number: Int, in folder: URL) async throws -> URL {
        #if !APPSTORE
        if let served = await MachinePulls.shared.repo(of: folder) { return try await MachinePulls.shared.link(number, repo: served) }
        #endif
        let out = try await run(["pr", "view", String(number), "--json", "url", "--jq", ".url"], gh: true, in: folder)
        guard let url = URL(string: out.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Failure(message: "No such pull request.") }
        return url
    }

    /// Who the machine opens a folder's pull request as, where it says; nil while `gh` opens it.
    @MainActor static func opensAs(_ folder: URL) -> String? {
        #if APPSTORE
        nil
        #else
        MachinePulls.shared.repo(of: folder).flatMap { MachinePulls.shared.writer($0).login }
        #endif
    }

    /// Pushes the branch and opens the pull request; returns its link.
    static func openPullRequest(_ repo: URL, title: String, body: String, base: String) async throws -> URL? {
        #if !APPSTORE
        if let served = await MachinePulls.shared.repo(of: repo) {
            return try await MachinePulls.shared.open(repo: served, folder: repo, title: title, body: body, base: base)
        }
        #endif
        guard let branch = await current(repo) else { throw Failure(message: "No branch to open a pull request from.") }
        let dirty = try await run(dirtyArgs(repo), in: repo)
        if let problem = pullRequestProblem(dirty: dirty, branch: branch, base: base) { throw Failure(message: problem) }
        try await run(pushArgs(repo, remote: "origin", branch: branch), in: repo)
        let out = try await run(prCreateArgs(title: title, body: body, base: base, head: branch), gh: true, in: repo)
        return out.split(whereSeparator: \.isNewline).last.flatMap { URL(string: String($0)) }
    }
}

/// The projects the composer offers: the board's folders under their
/// project's name, past sessions' folders, and the ones opened lately; one
/// row a folder, by name.
enum ProjectList {
    struct Entry: Identifiable, Equatable {
        let name: String
        let folder: URL
        var id: String { folder.path }
    }

    static func make(board: [(name: String, folder: URL)], sessions: [URL], recent: [URL]) -> [Entry] {
        var byPath: [String: Entry] = [:]
        for url in sessions + recent { byPath[url.standardizedFileURL.path] = Entry(name: url.lastPathComponent, folder: url) }
        for (name, url) in board { byPath[url.standardizedFileURL.path] = Entry(name: name, folder: url) }
        return byPath.values.filter { !$0.folder.path.contains("/Luna/Chats/") }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func search(_ list: [Entry], _ query: String) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.folder.path.localizedCaseInsensitiveContains(q) }
    }

    /// "No project": a folder of its own in Luna's Application Support.
    static func chatFolder(id: UUID, root: URL) -> URL {
        root.appendingPathComponent("Chats").appendingPathComponent("chat-\(id.uuidString.prefix(8).lowercased())")
    }

    static let recentKey = "agents.recentProjects"
}
