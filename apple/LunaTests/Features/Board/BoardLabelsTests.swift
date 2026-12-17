import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Labels: a hue from the palette's eight, and Settings → Board → Labels'
/// rename and delete, which reach every task, template and saved view.
@MainActor
struct BoardLabelsTests {
    private func make() throws -> (BoardStore, LunaStore) {
        let luna = try LunaStore(mode: .local(.testHost), inMemory: true)
        return (BoardStore(folders: ProjectFolders(defaults: nil)), luna)
    }

    @Test func newLabelsGoRoundThePalette() throws {
        let (store, _) = try make()
        store.ensureLabels((1...10).map { "L\($0)" })
        #expect(store.board.labels.map(\.hue) == [0, 1, 2, 3, 4, 5, 6, 7, 0, 1])
        #expect(store.board.labels.allSatisfy { BoardPalette.hexes.indices.contains($0.hue) })
    }

    @Test func anOldOutOfRangeHueShowsAsItsSwatch() {
        #expect(BoardLabelsSection.swatch(9) == 1)
        #expect(BoardLabelsSection.swatch(8) == 0)
        #expect(BoardLabelsSection.swatch(-1) == 7)
        #expect(BoardPalette.hex(9) == BoardPalette.hexes[BoardLabelsSection.swatch(9)], "the cards draw the same colour")
    }

    @Test func renamingReachesEveryTaskTemplateAndView() throws {
        let (store, _) = try make()
        store.ensureLabels(["deep", "Review"])
        let a = store.addTask(title: "A", labels: ["deep", "Review"])
        let b = store.addTask(title: "B", labels: ["Deep"])
        let c = store.addTask(title: "C", labels: ["Review"])
        store.saveTemplate(BoardTemplate(title: "T", labels: ["deep"]))
        var filter = BoardLogic.Filter(); filter.labels = ["deep"]
        _ = store.saveView(named: "Mine", filter: filter)

        #expect(store.renameLabel("deep", to: "  Focus  "))
        #expect(store.board.labels.map(\.name) == ["Focus", "Review"])
        #expect(store.task(a.id)?.labels == ["Focus", "Review"])
        #expect(store.task(b.id)?.labels == ["Focus"], "matched as the cards match it, case aside")
        #expect(store.task(c.id)?.labels == ["Review"])
        #expect(store.board.templates.first?.labels == ["Focus"])
        #expect(store.board.savedViews.first?.filter.labels == ["Focus"])
    }

    @Test func aRenameToAnotherLabelsNameOrNothingIsRefused() throws {
        let (store, _) = try make()
        store.ensureLabels(["Deep", "Review"])
        #expect(!store.renameLabel("Deep", to: "review"))
        #expect(!store.renameLabel("Deep", to: "   "))
        #expect(store.renameLabel("Deep", to: "deep"), "a change of case alone is kept")
        #expect(store.board.labels.map(\.name) == ["deep", "Review"])
    }

    @Test func deletingTakesItOffEveryTaskAndKeepsTheTasks() throws {
        let (store, _) = try make()
        store.ensureLabels(["Deep", "Review"])
        let a = store.addTask(title: "A", labels: ["Deep", "Review"])
        let b = store.addTask(title: "B", labels: ["deep"])
        store.saveTemplate(BoardTemplate(title: "T", labels: ["Deep"]))
        #expect(store.uses(ofLabel: "Deep") == 2)
        store.deleteLabel("Deep")
        #expect(store.board.labels.map(\.name) == ["Review"])
        #expect(store.task(a.id)?.labels == ["Review"])
        #expect(store.task(b.id)?.labels == [])
        #expect(store.board.templates.first?.labels == [])
        #expect(BoardLabelsSection.deleteMessage("Deep", uses: 2) == "It comes off the 2 tasks that have it. The tasks stay.")
        #expect(BoardLabelsSection.deleteMessage("Deep", uses: 1) == "It comes off the task that has it. The tasks stay.")
        #expect(BoardLabelsSection.deleteMessage("Deep", uses: 0) == "No task has it.")
    }
}
