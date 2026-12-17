import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Luna UI Study's Filters page: several values a category (any of
/// them), categories together (all of them), each category's value on the
/// rail and its token, live counts with the rest applied, saved views.
struct BoardFiltersTests {
    private let luna = BoardProject(name: "luna-notch", hue: 0)
    private let site = BoardProject(name: "site", hue: 3)

    private func task(_ n: Int, _ column: String = BoardStage.intake.rawValue) -> BoardTask {
        BoardTask(number: n, title: "Task \(n)", columnId: column, order: Double(n))
    }

    private func board(_ tasks: [BoardTask]) -> Board {
        var b = Board()
        b.projects = [luna, site]
        b.tasks = tasks
        return b
    }

    private var sample: [BoardTask] {
        var a = task(1, BoardStage.build.rawValue); a.projectId = luna.id; a.priority = .urgent; a.labels = ["hooks"]
        var b = task(2, BoardStage.verify.rawValue); b.projectId = luna.id; b.priority = .high; b.kind = .bug
        var c = task(3, BoardStage.build.rawValue); c.projectId = site.id; c.agent = .codex
        c.runs = [BoardRun(id: UUID(), agentSessionId: nil, kind: .codex, startedAt: Date())]
        var d = task(4); d.dueAt = Date().addingTimeInterval(-3600)
        return [a, b, c, d]
    }

    @Test func valuesInACategoryWidenAndCategoriesNarrow() {
        let all = sample, b = board(all)
        var f = BoardLogic.Filter()
        f.stages = [BoardStage.build.rawValue, BoardStage.verify.rawValue]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [1, 2, 3], "Build or Verify")
        f.projects = [luna.id]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [1, 2], "and luna-notch")
        f.priorities = [.urgent]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [1])
        f.priorities = [.urgent, .high]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [1, 2])
    }

    @Test func runsAndDueSayWhatTheyMean() {
        let all = sample, b = board(all)
        let ids = Dictionary(uniqueKeysWithValues: all.map { ($0.number, $0.id) })
        var f = BoardLogic.Filter()
        f.runs = [.never]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [1, 2, 4])
        f.runs = [.hasRun]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [3])
        f.runs = [.running, .waiting]
        #expect(BoardLogic.filtered(all, board: b, filter: f, waiting: [ids[2]!], running: [ids[3]!]).map(\.number) == [2, 3])
        f = BoardLogic.Filter(); f.dues = [.overdue]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [4])
        f.dues = [.none]
        #expect(BoardLogic.filtered(all, board: b, filter: f).map(\.number) == [1, 2, 3])
    }

    @Test func theProjectAccessorReadsAndWritesOne() {
        var f = BoardLogic.Filter(project: luna.id)
        f.runs = [.waiting]
        #expect(f.project == luna.id && f.runs == [.waiting])
        f.projects.insert(site.id)
        #expect(f.project == nil, "two projects are not one")
        #expect(f.activeCount == 2)
        #expect(f.cleared == BoardLogic.Filter() && !f.isEmpty)
    }

    @Test func dueSoonLeavesOverdueToItsOwnOption() {
        let now = Date()
        var late = task(1); late.dueAt = now.addingTimeInterval(-3600)
        var soon = task(2); soon.dueAt = now.addingTimeInterval(86400)
        var f = BoardLogic.Filter(); f.dues = [.soon]
        #expect(BoardLogic.filtered([late, soon], board: board([late, soon]), filter: f, now: now).map(\.number) == [2])
    }

    @Test func countsAreWhatTheBoardShowsNotEveryDoneCardEver() {
        var open = task(1); open.projectId = luna.id
        var old = task(2, BoardStage.done.rawValue); old.projectId = luna.id; old.completedAt = Date().addingTimeInterval(-40 * 86400)
        var fresh = task(3, BoardStage.done.rawValue); fresh.projectId = luna.id; fresh.completedAt = Date().addingTimeInterval(-86400)
        let b = board([open, old, fresh])
        let counts = BoardFilterCategory.counts(filter: .init(), board: b)
        #expect(counts["project:\(luna.id.uuidString)"] == 2, "open, and Done inside its window")
        #expect(counts["stage:\(BoardStage.done.rawValue)"] == 1)
    }

    @Test func aPickedProjectThatWasArchivedOrDeletedCanStillBeSeenAndUnticked() {
        var b = board([])
        b.projects[0].archived = true
        let gone = UUID()
        var f = BoardLogic.Filter(); f.projects = [luna.id, gone]
        let ids = BoardFilterCategory.project.options(b, keeping: BoardFilterCategory.project.selected(f)).map(\.id)
        #expect(ids.contains(luna.id.uuidString) && ids.contains(gone.uuidString))
        #expect(BoardFilterCategory.project.value(f, board: b) == "luna-notch (archived), A deleted project")
        #expect(!BoardFilterCategory.project.options(b).map(\.id).contains(luna.id.uuidString), "not offered unless picked")
    }

    /// A project switched off on the Harness: its tickets leave the board and Today until it is picked in the Filter,
    /// where it is offered as paused.
    @Test func aPausedProjectsTicketsShowOnlyWhenItIsPicked() {
        var b = board(sample)
        b.projects[1].paused = true
        let shown = BoardLogic.filtered(b.tasks, board: b, filter: .init()).map(\.number)
        #expect(shown == [1, 2, 4], "site's ticket is hidden; one with no project stays")
        var f = BoardLogic.Filter(); f.projects = [site.id]
        #expect(BoardLogic.filtered(b.tasks, board: b, filter: f).map(\.number) == [3], "picked: shown")
        let options = BoardFilterCategory.project.options(b)
        #expect(options.first { $0.id == site.id.uuidString }?.title == "site (paused)")
    }

    @Test func aCategorysValueIsAnyANameTwoNamesOrACount() {
        let b = board(sample)
        var f = BoardLogic.Filter()
        #expect(BoardFilterCategory.stage.value(f, board: b) == "Any")
        f.stages = [BoardStage.build.rawValue]
        #expect(BoardFilterCategory.stage.value(f, board: b) == "Build")
        f.stages.insert(BoardStage.verify.rawValue)
        #expect(BoardFilterCategory.stage.value(f, board: b) == "Build, Verify", "in the stages' order")
        #expect(BoardFilterCategory.stage.value(f, board: b, short: true) == "2", "the rail counts past one")
        var gone = BoardLogic.Filter(); gone.labels = ["retired"]
        #expect(BoardFilterCategory.label.value(gone, board: b) == "retired", "a label no card carries is still named")
        f.stages.insert(BoardStage.ship.rawValue)
        #expect(BoardFilterCategory.stage.value(f, board: b) == "3")
        f.projects = [luna.id]
        #expect(BoardFilterCategory.project.value(f, board: b) == "luna-notch")
        #expect(BoardFilterCategory.active(f) == [.project, .stage], "the tokens, in the rail's order")
    }

    @Test func tickingLeavesTheViewItCameFrom() {
        var f = BoardSidebar.filter(for: .running)
        #expect(f.view == "Agents working")
        f = BoardFilterCategory.label.toggling(f, "hooks")
        #expect(f.view == nil && f.labels == ["hooks"] && f.runs == [.running])
        f = BoardFilterCategory.label.toggling(f, "hooks")
        #expect(f.labels.isEmpty)
        f = BoardFilterCategory.runs.setting(f, to: [])
        #expect(f.activeCount == 0 && !BoardFilterBar.shows(f))
        #expect(BoardFilterBar.shows(BoardSidebar.filter(for: .due)))
    }

    @Test func countsAreWhatIsLeftWithTheRestApplied() {
        let all = sample, b = board(all)
        var f = BoardLogic.Filter()
        f.projects = [luna.id]
        f.stages = [BoardStage.build.rawValue]
        // Stage's counts keep luna-notch and drop Build: what each stage would show.
        #expect(BoardFilterCategory.stage.count(BoardStage.build.rawValue, filter: f, tasks: all, board: b) == 1)
        #expect(BoardFilterCategory.stage.count(BoardStage.verify.rawValue, filter: f, tasks: all, board: b) == 1)
        #expect(BoardFilterCategory.stage.count(BoardStage.intake.rawValue, filter: f, tasks: all, board: b) == 0)
        // Project's counts keep Build.
        #expect(BoardFilterCategory.project.count(site.id.uuidString, filter: f, tasks: all, board: b) == 1)
    }

    @Test func typingSearchesEveryCategory() {
        var t = task(1); t.labels = ["hooks"]
        let b = board([t])
        let rows = BoardFilterMenu.rows(board: b, category: .project, search: "ho")
        #expect(rows.contains { $0.category == .label && $0.option.id == "hooks" })
        #expect(BoardFilterMenu.rows(board: b, category: .stage, search: "").count == BoardStage.allCases.count)
        #expect(BoardFilterMenu.rows(board: b, category: .stage, search: "verif").map(\.option.title) == ["Verify"])
        #expect(BoardFilterMenu.step(0, by: -1, count: 3) == 2 && BoardFilterMenu.step(2, by: 1, count: 3) == 0)
    }

    @Test func theHeaderSaysWhatMatches() {
        #expect(BoardView.summary(matching: 4, open: 10) == "4 of 10 open match")
        var f = BoardSidebar.filter(for: .running)
        #expect(BoardView.title(filter: f, board: board([])) == "Agents working")
        f.view = nil; f.projects = [luna.id]
        #expect(BoardView.title(filter: f, board: board([])) == "luna-notch")
    }

    @Test func displaysOnCardsAreTheStudys() {
        #expect(BoardViewOptions.allProperties.map(BoardDisplayMenu.title) ==
                ["ID", "Project", "Labels", "Estimate", "PR", "Type", "Branch", "Effort", "Updated"], "priority always leads a card: no switch; no agent chip, the design draws none")
        #expect(BoardViewOptions.GroupBy.status.label == "Stage" && BoardViewOptions.DoneWindow.week.label == "This week")
    }

    @Test func aSavedViewReadsLenientlyAndOneBadViewLosesNoOther() throws {
        let f = try JSONDecoder().decode(BoardLogic.Filter.self, from: Data(#"{"kinds":["bug","someday"],"agents":["gone"],"stages":["build"]}"#.utf8))
        #expect(f.kinds == [.bug] && f.agents.isEmpty && f.stages == ["build"] && f.query.isEmpty && f.view == nil,
                "missing keys take their defaults, unknown values are left out")
        let json = #"{"savedViews":[{"id":"\#(UUID().uuidString)","name":"Good","filter":{}},{"name":42},{"id":"\#(UUID().uuidString)","name":"Also","filter":{"runs":["running"]}}]}"#
        let b = try JSONDecoder().decode(Board.self, from: Data(json.utf8))
        #expect(b.savedViews.map(\.name) == ["Good", "Also"])
    }

    @Test func aFilterRoundTripsAndAnOldBoardHasNoViews() throws {
        var f = BoardLogic.Filter()
        f.stages = ["build"]; f.kinds = [.bug]; f.runs = [.running]; f.dues = [.soon]; f.view = "Mine"
        let data = try JSONEncoder().encode(f)
        #expect(try JSONDecoder().decode(BoardLogic.Filter.self, from: data) == f)
        let old = try JSONDecoder().decode(Board.self, from: Data("{}".utf8))
        #expect(old.savedViews.isEmpty)
    }
}

/// Save as view: the store keeps the tokens under a name, the sidebar lists it.
@MainActor
struct BoardSavedViewsTests {
    private func make() -> BoardStore {
        let lunaStore = try! LunaStore(mode: .local(.testHost), inMemory: true)
        return BoardStore(folders: ProjectFolders(defaults: nil), now: { Date() })
    }

    @Test func aViewKeepsItsTokensNotTheSearch() {
        let store = make()
        var f = BoardLogic.Filter(query: "chip")
        f.stages = ["build", "verify"]; f.view = "Old"
        let saved = store.saveView(named: "  Hooks in flight ", filter: f)
        #expect(saved?.name == "Hooks in flight")
        #expect(store.board.savedViews.count == 1)
        #expect(store.board.savedViews[0].filter.query.isEmpty && store.board.savedViews[0].filter.view == nil)
        #expect(store.board.savedViews[0].filter.stages == ["build", "verify"])
        let picked = BoardSidebar.filter(for: store.board.savedViews[0], query: "x")
        #expect(picked.view == "Hooks in flight" && picked.query == "x" && picked.stages == ["build", "verify"])
    }

    @Test func aViewNeverTakesABuiltInsName() {
        let store = make()
        var f = BoardLogic.Filter(); f.labels = ["a"]
        #expect(store.saveView(named: "due soon", filter: f) == nil && store.board.savedViews.isEmpty)
        #expect(!SaveViewPopover.canSave("Waiting on you") && SaveViewPopover.canSave("Mine") && !SaveViewPopover.canSave("  "))
    }

    @Test func aViewDeletedElsewhereIsNoLongerThere() {
        let store = make()
        let v = store.saveView(named: "Mine", filter: .init())!
        #expect(BoardSidebar.viewExists("Mine", in: store.board) && BoardSidebar.viewExists("Due soon", in: store.board))
        store.deleteView(v.id)
        #expect(!BoardSidebar.viewExists("Mine", in: store.board))
    }

    @Test func aNameSavedAgainTakesTheNewTokensAndDeleteRemovesIt() {
        let store = make()
        var f = BoardLogic.Filter(); f.labels = ["a"]
        let first = store.saveView(named: "Mine", filter: f)
        f.labels = ["b"]
        let again = store.saveView(named: "mine", filter: f)
        #expect(store.board.savedViews.count == 1 && again?.id == first?.id && store.board.savedViews[0].filter.labels == ["b"])
        #expect(store.saveView(named: "  ", filter: f) == nil)
        store.deleteView(store.board.savedViews[0].id)
        #expect(store.board.savedViews.isEmpty)
    }
}
