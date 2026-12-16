import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A GitHub host written one way, and a repository as a remote, a pull request's link or a folder names it.
struct GitHubRepoRefTests {

    private static func pr(_ n: Int, repo: String = "o/a", host: String = "github.com") -> GitHubPullRequest {
        GitHubPullRequest(repository: repo, number: n, title: "PR \(n)", url: URL(string: "https://\(host)/\(repo)/pull/\(n)")!,
                          author: "me", branch: "b\(n)", isDraft: false, updatedAt: Date(timeIntervalSince1970: 0),
                          checks: .passing, review: .none, hasConflicts: false)
    }

    @Test func hostsAreWrittenOneWay() {
        #expect(GitHubHost.normalize("https://github.acme.com/") == "github.acme.com")
        #expect(GitHubHost.normalize(" API.GitHub.com ") == "github.com")
        #expect(GitHubHost.normalize("www.github.com") == "github.com")
        #expect(GitHubHost.normalize("") == "github.com", "an empty host is github.com")
    }

    // MARK: - Remotes

    @Test func aRemoteIsReadWithItsHostSshOrHttps() {
        #expect(GitHubRepoRef.parse(remote: "git@github.com:HigorAlves/luna-notch.git")
                == GitHubRepoRef(host: "github.com", owner: "HigorAlves", name: "luna-notch"))
        #expect(GitHubRepoRef.parse(remote: "https://github.com/acme-corp/luna-tui")?.key == "github.com/acme-corp/luna-tui")
        #expect(GitHubRepoRef.parse(remote: "ssh://git@github.acme.com:22/platform/orc.git")?.host == "github.acme.com")
        #expect(GitHubRepoRef.parse(remote: "https://user@github.com/o/a.git")?.nameWithOwner == "o/a")
        #expect(GitHubRepoRef.parse(remote: "/Users/me/elsewhere") == nil)
    }

    @Test func aPullRequestKnowsItsRepositoryByItsLink() {
        #expect(GitHubRepoRef.of(Self.pr(1, repo: "platform/orc", host: "github.acme.com")).key == "github.acme.com/platform/orc")
    }

    @Test func aFolderFindsItsConfigInAWorktreeOrASubfolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "gh-acct-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let repo = root.appending(path: "repo"), sub = repo.appending(path: "src/deep")
        try fm.createDirectory(at: repo.appending(path: ".git/worktrees/wt"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = git@github.com:o/a.git\n".write(to: repo.appending(path: ".git/config"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: repo.appending(path: ".git/worktrees/wt/commondir"), atomically: true, encoding: .utf8)
        let wt = root.appending(path: "repo-worktrees/wt")
        try fm.createDirectory(at: wt, withIntermediateDirectories: true)
        try "gitdir: \(repo.path)/.git/worktrees/wt\n".write(to: wt.appending(path: ".git"), atomically: true, encoding: .utf8)

        #expect(GitHubRepoRef.origin(of: sub)?.key == "github.com/o/a", "a subfolder walks up to its checkout")
        #expect(GitHubRepoRef.origin(of: wt)?.key == "github.com/o/a", "a worktree reads its repository's config")
        #expect(GitHubRepoRef.origin(of: root) == nil)
    }
}
