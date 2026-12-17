import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The changes the views used to make by hand, each with its name.
@MainActor
struct BoardVerbsTests {
    private static let now = Date(timeIntervalSince1970: 1_760_000_000)
    private func make() -> BoardStore {
        BoardStore(folders: ProjectFolders(defaults: nil), now: { Self.now })
    }

    @Test func movingToAProjectTakesItsNextNumberOnce() {
        let store = make()
        let p = store.addProject(named: "luna")
        let a = store.addTask(title: "A", project: p.id), b = store.addTask(title: "B")
        store.moveToProject(b.id, p.id)
        #expect(store.task(b.id)?.projectId == p.id && store.task(b.id)?.updatedAt == Self.now)
        store.moveToProject(b.id, p.id)
        store.moveToProject(b.id, UUID())
        #expect(store.task(b.id)?.projectId == p.id, "a project that isn't there changes nothing")
    }

    /// Unstamped, another Mac would keep the project it had.
    @Test func theTasksOwnPickerSaysItChangedToo() {
        let store = make()
        let p = store.addProject(named: "luna"), t = store.addTask(title: "C")
        #expect(store.task(t.id)?.updatedAt != Self.now)
        TaskPickers(taskId: t.id, store: store).setProject(p.id)
        #expect(store.task(t.id)?.projectId == p.id && store.task(t.id)?.updatedAt == Self.now)
    }

    @Test func aKeptPlanIsOneUndo() {
        let store = make()
        let late = store.addTask(title: "Late", day: "2025-10-01"), open = store.addTask(title: "Open", day: "2025-10-09", estimate: 25)
        store.ensureLabels(["deep"])
        let was = [late, open]
        var undo = BoardPlanUndo()
        for t in was { undo.tasks[t.id] = .init(day: store.task(t.id)?.day, start: t.startMinute, estimate: t.estimateMinutes, labels: t.labels) }
        store.applyDayPlan([.init(taskId: late.id, title: "Late", start: 540, minutes: 45), .init(taskId: open.id, title: "Open", start: 600, minutes: 30)],
                           on: "2025-10-09")
        #expect(store.task(late.id)?.day == "2025-10-09" && store.task(late.id)?.startMinute == 540 && store.task(late.id)?.estimateMinutes == 45)
        #expect(store.task(open.id)?.startMinute == 600 && store.task(open.id)?.estimateMinutes == 25, "its own estimate stays")
        store.setEstimates([.init(taskId: open.id, minutes: 90, label: "deep")])
        #expect(store.task(open.id)?.estimateMinutes == 90 && store.task(open.id)?.labels == ["deep"])
        undo.focusBlocks = store.keepFocusBlocks([.init(start: 780, minutes: 30, taskId: open.id)], on: "2025-10-09")
        #expect(store.board.focusBlocks.count == 1 && undo.focusBlocks.count == 1)
        store.undoPlan(undo)
        #expect(store.board.focusBlocks.isEmpty)
        #expect(store.task(open.id)?.startMinute == nil && store.task(open.id)?.estimateMinutes == 25 && store.task(open.id)?.labels == [])
        #expect(store.task(late.id)?.estimateMinutes == nil && store.task(late.id)?.startMinute == nil)
    }

    @Test func aKeptFocusBlockIsRemovedByItself() {
        let store = make()
        let kept = store.keepFocusBlocks([.init(start: 540, minutes: 30, taskId: nil), .init(start: 600, minutes: 30, taskId: nil)],
                                         on: "2025-10-09")
        #expect(kept.count == 2)
        store.removeFocusBlock(kept[0])
        #expect(store.board.focusBlocks.map(\.id) == [kept[1]])
    }

    @Test func aRecipeDeletedTakesItsProjectsBackToClaudeCode() {
        let store = make()
        let p = store.addProject(named: "luna"), other = store.addProject(named: "site")
        var r = HarnessRecipe(id: "user.flow", name: "Flow", agent: .claudeCode, start: "{{task.brief}}")
        store.saveRecipe(r)
        r.name = "Flow 2"
        store.saveRecipe(r)
        #expect(store.board.harnesses.map(\.name) == ["Flow 2"], "saved again is the same recipe")
        store.editProject(p.id) { $0.harnessId = r.id }
        let before = store.board.project(other.id)?.harnessId
        store.deleteRecipe(r.id)
        #expect(store.board.harnesses.isEmpty && store.board.project(p.id)?.harnessId == HarnessRecipe.claudeCodeId)
        #expect(store.board.project(other.id)?.harnessId == before)
    }

    /// A change made outside the store has a name there: a raw one reaches no backend.
    @Test func noViewChangesTheBoardByHand() throws {
        let app = LunaSources.appRoot.appending(path: "Luna")
        let raw = try Regex(#"(?:\b[sS]tore|\bboard|BoardStore\.shared)\.update\s*[({]"#)
        var found: [String] = []
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            for (n, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.firstMatch(of: raw) != nil { found.append("\(file.lastPathComponent):\(n + 1)") }
        }
        #expect(found.isEmpty, "a raw change of the board: \(found)")
    }
}
