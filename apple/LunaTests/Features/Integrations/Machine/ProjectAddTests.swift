import Foundation
import Testing
@testable import Luna

/// Settings → Harness → Projects → Add, as Sessions' Open project lists it: the repositories on this Mac, each by its
/// GitHub remote, the ones already a project marked.
struct ProjectAddTests {
    private func repo(_ name: String, remote: String?) -> RepoDiscovery.Repo {
        RepoDiscovery.Repo(path: "/Users/me/Developer/\(name)", name: name, group: nil, remote: remote, branch: "main", changed: nil)
    }

    @Test func pickAddsMarksOrRefusesAFolder() {
        #expect(ProjectAddSheet.pick(repo("discover", remote: "acme/discover"), projects: []) == .add("acme/discover"), "a folder is added by its GitHub remote")
        #expect(ProjectAddSheet.pick(repo("luna", remote: "HigorAlves/luna-notch"), projects: ["higoralves/LUNA-NOTCH"]) == .project("HigorAlves/luna-notch"), "one already a project is marked, not added again")
        #expect(ProjectAddSheet.pick(repo("scratch", remote: nil), projects: []) == .noRemote, "a folder with no GitHub remote can't be one")
    }

    @Test func theTypedLinkWinsOverThePick() {
        #expect(ProjectAddSheet.repository(typed: "https://github.com/acme/other", picked: "acme/discover") == "acme/other")
        #expect(ProjectAddSheet.repository(typed: "  ", picked: "acme/discover") == "acme/discover")
        #expect(ProjectAddSheet.repository(typed: "", picked: nil) == nil)
    }
}
