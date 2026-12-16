import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// New project's discovery: repositories in the root, or one or two folders down (~/Developer/work/orchid/app),
/// worktrees skipped, a repository's own folders never walked, only a name, a remote, a branch and a time read.
struct RepoDiscoveryTests {
    private func makeRepo(_ url: URL, remote: String? = nil, branch: String = "main") throws {
        let git = url.appending(path: ".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        try "ref: refs/heads/\(branch)\n".write(to: git.appending(path: "HEAD"), atomically: true, encoding: .utf8)
        var config = "[core]\n\tbare = false\n"
        if let remote { config += "[remote \"origin\"]\n\turl = \(remote)\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n" }
        try config.write(to: git.appending(path: "config"), atomically: true, encoding: .utf8)
    }

    @Test func itFindsReposInTheRootAndOneFolderDownAndSkipsWorktrees() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "luna-repos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try makeRepo(root.appending(path: "luna-tui"), remote: "git@github.com:HigorAlves/luna-tui.git")
        try makeRepo(root.appending(path: "itafest/backend"), remote: "https://github.com/itafest/backend.git", branch: "develop")
        try makeRepo(root.appending(path: "work/orchid/gatherapi"), remote: "git@github.com:orchid/gatherapi.git")
        try makeRepo(root.appending(path: "work/a/b/too-deep"))
        try makeRepo(root.appending(path: "luna-tui/packages/inner"), remote: "git@github.com:x/inner.git")
        let worktree = root.appending(path: "luna-tui-wt")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: /x/.git/worktrees/wt\n".write(to: worktree.appending(path: ".git"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appending(path: "notes"), withIntermediateDirectories: true)

        let repos = RepoDiscovery.scan(root)
        #expect(Set(repos.map(\.name)) == ["luna-tui", "backend", "gatherapi"], "a worktree, three folders down and inside a repository are skipped")
        #expect(repos.first { $0.name == "gatherapi" }?.group == "work/orchid" && repos.first { $0.name == "gatherapi" }?.remote == "orchid/gatherapi")
        let tui = try #require(repos.first { $0.name == "luna-tui" })
        #expect(tui.group == nil && tui.remote == "HigorAlves/luna-tui" && tui.branch == "main" && tui.changed != nil)
        let backend = try #require(repos.first { $0.name == "backend" })
        #expect(backend.group == "itafest" && backend.remote == "itafest/backend" && backend.branch == "develop")
        #expect(NewProjectSheet.groups(repos, query: "").map(\.group).contains("itafest"))
        #expect(NewProjectSheet.groups(repos, query: "tui").flatMap(\.repos).map(\.name) == ["luna-tui"])
    }

    @Test func itReadsARowLikeTheStudy() {
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let r = RepoDiscovery.Repo(path: "/d/luna-tui", name: "luna-tui", group: "projects", remote: "HigorAlves/luna-tui", branch: "main",
                                   changed: now.addingTimeInterval(-2 * 3600))
        #expect(RepoDiscovery.line(r, now: now) == "HigorAlves/luna-tui · main · 2 h ago")
        let bare = RepoDiscovery.Repo(path: "/d/workbench", name: "workbench", group: nil, remote: nil, branch: nil, changed: now.addingTimeInterval(-60 * 86400))
        #expect(RepoDiscovery.line(bare, now: now) == "no remote · 2 mo ago")
        #expect(RepoDiscovery.branch(head: "a1b2c3\n") == nil, "detached: no branch")
        #expect(RepoDiscovery.remote(config: "[remote \"upstream\"]\n\turl = git@github.com:a/b.git\n") == nil, "origin only")
        let config = "[remote \"fork\"]\n\turl = git@github.com:z/b.git\n[remote \"upstream\"]\n\turl = git@github.com:a/b.git\n"
            + "[branch \"main\"]\n\tremote = origin\n[remote \"origin\"]\n\tpushurl = x\n\turl = https://github.com/me/b.git\n"
        #expect(RepoDiscovery.remotes(config: config).map(\.name) == ["origin", "upstream", "fork"], "origin, upstream, then the rest")
        #expect(RepoDiscovery.remotes(config: config).map(\.repository) == ["me/b", "a/b", "z/b"])
        #expect(RepoDiscovery.root(defaults: nil).lastPathComponent == "Developer")
    }
}
