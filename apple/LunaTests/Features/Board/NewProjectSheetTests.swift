import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Open project, for Sessions: which one is picked first, the words, and what a pick becomes.
@MainActor
struct NewProjectSheetTests {
    private func repo(_ path: String) -> RepoDiscovery.Repo {
        RepoDiscovery.Repo(path: path, name: URL(fileURLWithPath: path).lastPathComponent, group: nil, remote: nil, branch: "main", changed: nil)
    }

    private func make() -> BoardStore {
        BoardStore(folders: ProjectFolders(defaults: nil))
    }

    @Test func theFirstPickIsTheCurrentFolderWhenListedElseTheFirst() {
        let repos = [repo("/d/luna-notch"), repo("/d/luna-tui"), repo("/d/site")]
        #expect(NewProjectSheet.firstPick(repos, current: nil) == "/d/luna-notch")
        #expect(NewProjectSheet.firstPick(repos, current: URL(fileURLWithPath: "/d/site/")) == "/d/site")
        #expect(NewProjectSheet.firstPick(repos, current: URL(fileURLWithPath: "/elsewhere")) == "/d/luna-notch")
        #expect(NewProjectSheet.firstPick([], current: nil) == nil)
    }

    @Test func theWordsAreOpening() {
        #expect(NewProjectSheet.action("luna-tui") == "Open luna-tui")
        #expect(NewProjectSheet.action(nil) == "Open")
    }

    /// Sessions' Open project is the machine's project a folder is; any other folder is opened for the session alone.
    @Test func openingAFolderIsTheMachinesProjectOrTheFolderAlone() {
        let store = make()
        let existing = store.addProject(named: "Luna", folder: URL(fileURLWithPath: "/d/luna-notch"))
        let before = store.board.projects.count
        let downloads = NewProjectSheet.open(URL(fileURLWithPath: "/Users/me/Downloads"), in: store)
        #expect(downloads.project == nil && downloads.folder.path == "/Users/me/Downloads")
        let repo = NewProjectSheet.open(URL(fileURLWithPath: "/d/luna-tui"), in: store)
        #expect(repo.project == nil && repo.folder.path == "/d/luna-tui", "a project is added in Settings → Machine → Projects, never here")
        let known = NewProjectSheet.open(URL(fileURLWithPath: "/d/luna-notch/"), in: store)
        #expect(known.project == existing.id && known.folder.path == "/d/luna-notch", "a folder already a project is that project")
        #expect(store.board.projects.count == before, "the board is not changed by a session's folder")
    }

    @Test func openingListsYourProjectsTheScanDidNotFindFirst() {
        let found = [RepoDiscovery.Repo(path: "/Users/me/Developer/luna", name: "luna", group: nil, remote: nil, branch: nil, changed: nil)]
        let known: [(name: String, folder: URL)] = [
            ("luna", URL(fileURLWithPath: "/Users/me/Developer/luna")),
            ("site", URL(fileURLWithPath: "/Volumes/Work/site")),
            ("Archive", URL(fileURLWithPath: "/Users/me/Old/archive")),
            ("site again", URL(fileURLWithPath: "/Volumes/Work/site/")),
        ]
        let extra = NewProjectSheet.elsewhere(known, found: found)
        #expect(extra.map(\.name) == ["Archive", "site"], "only the ones not found, once each, by name")
        #expect(extra.allSatisfy { $0.group == NewProjectSheet.elsewhereGroup })
    }
}
