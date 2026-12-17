import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The store with no machine behind it: it holds what it is handed and sends nothing; every verb that needs the machine says so.
@MainActor
struct BoardStoreTests {
    private func make() -> BoardStore { BoardStore(folders: ProjectFolders(defaults: nil)) }

    @Test func withNoMachineTheBoardIsEmptyAndSaysToConnectOne() {
        let store = make()
        #expect(store.board.tasks.isEmpty && !store.board.hasMachine)
        #expect(store.readOnly == "Connect a Harness to use the board.")
    }

    @Test func aVerbThatNeedsTheMachineIsRefusedWithTheReason() {
        let store = make()
        let t = store.addTask(title: "T")
        #expect(!store.place(t.id, to: .triage) && store.refusal?.why == "Connect a Harness to use the board.")
        #expect(!store.start(t.id))
        store.delete(t.id)
        #expect(store.asking == nil, "nothing to ask: there is no machine to delete on")
        store.setDone(t.id, true)
        #expect(store.task(t.id) != nil)
    }

    @Test func foldingAStageIsABoardChange() {
        let store = make()
        #expect(store.board.collapsed == [.done])
        store.setCollapsed(.verify, true)
        store.setCollapsed(.done, false)
        #expect(store.board.collapsed == [.verify])
    }

    @Test func newCardsLandInIntakeAndTheDayTurns() {
        var now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 14))!
        let store = BoardStore(folders: ProjectFolders(defaults: nil), now: { now })
        #expect(store.today == "2026-10-21")
        let t = store.addTask(title: "  Book the dentist  ", day: store.today)
        #expect(t.columnId == BoardStage.intake.rawValue && t.title == "Book the dentist" && t.number == 0, "the machine numbers its own")
        now = now.addingTimeInterval(86_400)
        store.dayChanged()
        #expect(store.today == "2026-10-22" && store.task(t.id)?.day == "2026-10-21", "rolling a card over is the machine's")
    }

    @Test func labelsTemplatesAndSavedViewsAreEditedOnTheBoard() {
        let store = make()
        store.ensureLabels(["Deep work", "Review"])
        store.ensureLabels(["deep work"])
        #expect(store.board.labels.map(\.name) == ["Deep work", "Review"])
        let t = store.addTask(title: "T", labels: ["Review"])
        #expect(store.renameLabel("Review", to: "Code review") && store.task(t.id)?.labels == ["Code review"])
        store.deleteLabel("Code review")
        #expect(store.task(t.id)?.labels.isEmpty == true)
        let saved = store.saveView(named: "Mine", filter: BoardLogic.Filter(query: "x"))
        #expect(saved?.filter.query.isEmpty == true && store.board.savedViews.count == 1, "the search is not kept")
        #expect(store.saveView(named: "Everything", filter: BoardLogic.Filter()) == nil, "a built-in's name is reserved")
    }
}
