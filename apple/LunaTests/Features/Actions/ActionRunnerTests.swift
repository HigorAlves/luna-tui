import Testing
import CoreGraphics
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A confirmed plan runs a window a turn through the one apply path, and one
/// undo puts the whole group back.
@MainActor
struct ActionRunnerTests {
    final class Hands: ActionHands {
        var applied: [(CGRect, DraggedWindow)] = []
        var refuse: Set<CGWindowID> = []
        /// What applying a move does besides: a real one is heard by
        /// `SnapCoordinator.onMoved`.
        var onApply: () -> Void = {}
        func apply(rect: CGRect, to window: DraggedWindow) -> SnapController.Outcome {
            applied.append((rect, window))
            onApply()
            if let id = window.windowID, refuse.contains(id) { return .refused("no") }
            return .applied(.init(rect: rect, frame: nil, screen: 0))
        }
        var parked: [DraggedWindow] = [], broughtBack: [Int] = [], focus: [FocusStep] = [], saved: [String?] = []
        var restored = 0
        /// Each window parked gets the next ticket, from 1, as `ParkedShelf` gives them.
        func park(_ w: DraggedWindow) -> Int? { parked.append(w); return parked.count }
        func bringBack(_ ticket: Int) -> Bool { broughtBack.append(ticket); return true }
        /// Whether a focus asked for begins: false as when one already runs.
        var focusBegins = true
        func startFocus(minutes: Int?, desk: UUID?) -> Bool {
            focus.append(.start(minutes: minutes, desk: desk))
            if focusBegins { focusRun = (focusRun ?? 0) + 1 }
            return focusBegins
        }
        /// Where a window is now, when a test moved it by hand; else unknown.
        var frames: [CGWindowID: CGRect] = [:]
        func frame(of window: DraggedWindow) -> CGRect? { window.windowID.flatMap { frames[$0] } }
        var shelfChanges = 0
        var focusRun: Int?
        func stopFocus() { focus.append(.stop); focusRun = nil }
        func restoreBeforeFocus() async { restored += 1 }
        func saveDesk(name: String?) -> String? { saved.append(name); return name ?? "Desk 2" }
    }

    func move(_ app: String, _ id: CGWindowID, from: CGRect, to: CGRect) -> PlannedMove {
        PlannedMove(window: .init(pid: pid_t(id), windowID: id, bundleId: nil, appName: app, frame: from), to: to)
    }
    let a = CGRect(x: 0, y: 0, width: 100, height: 100), b = CGRect(x: 100, y: 0, width: 100, height: 100)
    let c = CGRect(x: 200, y: 0, width: 100, height: 100)

    @Test func movesOneATurnInOrder() async {
        let hands = Hands(); var turns = 0
        let runner = ActionRunner(hands: hands, pause: { turns += 1 })
        let result = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b), move("Xcode", 2, from: b, to: a)], lines: [], done: ""))
        #expect(hands.applied.map(\.0) == [b, a])
        #expect(hands.applied.map(\.1.windowID) == [1, 2])
        #expect(hands.applied.map(\.1.frame) == [a, b], "each window as it was found")
        #expect(turns == 1, "a pause between two moves, none before the first")
        #expect(result == ActionRunner.RunResult(moved: 2, failed: []))
        #expect(!runner.isRunning)
    }

    @Test func oneUndoPutsTheWholeGroupBack() async {
        let hands = Hands(); var turns = 0
        let runner = ActionRunner(hands: hands, pause: { turns += 1 })
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b), move("Xcode", 2, from: b, to: c)], lines: [], done: ""))
        hands.applied = []; turns = 0
        #expect(runner.canUndo)
        #expect(await runner.undo())
        #expect(hands.applied.map(\.0) == [b, a], "Xcode back to b, then Safari back to a")
        #expect(hands.applied.map(\.1.frame) == [c, b], "each from where the run left it")
        #expect(turns == 1)
        #expect(!runner.canUndo)
        #expect(!(await runner.undo()), "the group is gone")
    }

    @Test func noGroupNoUndo() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        #expect(!(await runner.undo()))
        #expect(hands.applied.isEmpty)
    }

    @Test func anotherSnapEndsTheGroupsUndo() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b)], lines: [], done: ""))
        hands.applied = []
        runner.invalidate()
        #expect(!(await runner.undo()))
        #expect(hands.applied.isEmpty)
    }

    /// The run's own moves are heard like any snap's: they do not end it.
    @Test func theRunsOwnMovesKeepItsUndo() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        hands.onApply = { runner.invalidate() }
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b), move("Xcode", 2, from: b, to: a)], lines: [], done: ""))
        #expect(runner.canUndo)
        #expect(await runner.undo())
        #expect(hands.applied.count == 4)
    }

    @Test func aRefusedMoveIsNamed() async {
        let hands = Hands(); hands.refuse = [2]
        let runner = ActionRunner(hands: hands, pause: {})
        let r = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b), move("Xcode", 2, from: b, to: a),
                                                    move("Notes", 3, from: c, to: b)], lines: [], done: ""))
        #expect(r.failed == ["Xcode"] && r.moved == 2, "the rest still ran")
        hands.applied = []
        #expect(await runner.undo())
        #expect(hands.applied.map(\.1.windowID) == [3, 1], "only what moved goes back")
    }
    // MARK: - Parking, bringing back, focus and desks

    @Test func parkAndFocusInOneRunAndOneUndo() async {
        let hands = Hands(); var turns = 0
        let runner = ActionRunner(hands: hands, pause: { turns += 1 })
        let w1 = WorldSnapshot.Window(pid: 5, windowID: 50, bundleId: "com.tinyspeck.slackmacgap", appName: "Slack", frame: a)
        let r = await runner.run(ActionPlan(park: [w1], focus: .start(minutes: 50, desk: nil), lines: [], done: ""))
        #expect(hands.parked.map(\.windowID) == [50])
        #expect(hands.focus == [.start(minutes: 50, desk: nil)])
        #expect(r.parked == 1 && r.focusStarted)
        #expect(runner.canUndo)

        #expect(await runner.undo())
        #expect(hands.focus.last == .stop)
        #expect(hands.restored == 1)
        #expect(hands.broughtBack == [1], "what the run parked comes back, by its ticket")
    }

    /// Parked windows come back by their tickets, each once.
    @Test func bringBackByTicketEachOnce() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        let r = await runner.run(ActionPlan(bringBack: [3, 1, 3], lines: [], done: ""))
        #expect(hands.broughtBack == [3, 1])
        #expect(r.broughtBack == 2)
    }

    @Test func theRunsOrderIsMovesParkBringBackFocusSave() async {
        let hands = Hands(); var log: [String] = []
        hands.onApply = { log.append("move") }
        let runner = ActionRunner(hands: hands, pause: { log.append("·") })
        let w1 = WorldSnapshot.Window(pid: 5, windowID: 50, bundleId: nil, appName: "Slack", frame: a)
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b)], park: [w1], bringBack: [0],
                                        focus: .stop, saveDesk: .some("Writing"), lines: [], done: ""))
        #expect(log == ["move", "·", "·"], "a pause between window acts: the move, the park, the bring-back")
        #expect(hands.parked.count == 1 && hands.broughtBack == [0] && hands.focus == [.stop] && hands.saved == ["Writing"])
    }

    @Test func saveADesk() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        let r = await runner.run(ActionPlan(saveDesk: .some(nil), lines: [], done: ""))
        #expect(hands.saved == [nil])
        #expect(r.savedDesk == "Desk 2")
        #expect(!runner.canUndo, "a saved desk is kept: nothing moved to put back")
    }

    /// Stopping a focus the run did not start is not undone: undo puts back
    /// what the run itself did.
    @Test func undoStopsOnlyAFocusTheRunStarted() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b)], focus: .stop, lines: [], done: ""))
        #expect(await runner.undo())
        #expect(hands.focus == [.stop], "no second stop")
        #expect(hands.restored == 0)
    }
    /// A window brought back from before the run: undo brings back only
    /// the run's own, by its ticket.
    @Test func undoBringsBackTheRunsOwnByTicket() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        let w1 = WorldSnapshot.Window(pid: 5, windowID: 50, bundleId: nil, appName: "Slack", frame: a)
        _ = await runner.run(ActionPlan(park: [w1], bringBack: [9], lines: [], done: ""))
        #expect(hands.broughtBack == [9])
        #expect(await runner.undo())
        #expect(hands.broughtBack == [9, 1])
    }
    // MARK: - The shelf, as the run finds it

    /// The live hands on a real shelf over a made-up bridge: parking as the
    /// app does it, and no window of the user's touched.
    func shelfHands() -> (hands: LiveActionHands, shelf: ParkedShelf, bridge: ParkedShelfTests.Bridge) {
        let name = "ActionRunnerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let service = SnapService(defaults: defaults, persists: false)
        let bridge = ParkedShelfTests.Bridge()
        bridge.apps = [5: (nil, "Slack"), 6: (nil, "Notes"), 7: (nil, "Mail")]
        let shelf = ParkedShelf(bridge: bridge, island: ParkedShelfTests.Island().hooks)
        service.attachShelf(shelf)
        return (LiveActionHands(snap: service, engine: PomodoroEngine(history: nil)), shelf, bridge)
    }

    /// A window put back by hand between the preview and ⏎: the plan still
    /// brings back the one it named, not whichever took its place.
    @Test func bringBackFindsTheWindowItNamedAtTheRun() async {
        let (hands, shelf, bridge) = shelfHands()
        bridge.add(pid: 5, a); bridge.add(pid: 6, b)
        shelf.park(DraggedWindow(id: 5, frame: a))
        shelf.park(DraggedWindow(id: 6, frame: b))
        var world = RequestPlannerTests().world
        world.parked = shelf.parked.map(WorldSnapshot.Parked.init)
        guard case .plan(let plan) = RequestPlanner.plan(LunaRequest(intent: .bringBack, apps: ["Notes"]), world: world)
        else { Issue.record("no plan"); return }
        shelf.putBack(0)
        let r = await ActionRunner(hands: hands, pause: {}).run(plan)
        #expect(r.broughtBack == 1 && shelf.parked.isEmpty, "Notes is back")
    }

    /// An app quitting mid-run moves the shelf under the run: its undo still
    /// brings back each window it parked.
    @Test func undoBringsBackWhatTheRunParkedWhateverLeftTheShelf() async {
        let (hands, shelf, bridge) = shelfHands()
        bridge.add(pid: 6, c); bridge.add(pid: 5, a); bridge.add(pid: 7, b)
        shelf.park(DraggedWindow(id: 6, frame: c))
        var quit = false
        let runner = ActionRunner(hands: hands, pause: {
            if !quit { quit = true; bridge.quit(6) }
        })
        let slack = WorldSnapshot.Window(pid: 5, windowID: 50, bundleId: nil, appName: "Slack", frame: a)
        let mail = WorldSnapshot.Window(pid: 7, windowID: 70, bundleId: nil, appName: "Mail", frame: b)
        let r = await runner.run(ActionPlan(park: [slack, mail], lines: [], done: ""))
        #expect(r.parked == 2 && shelf.parked.map(\.appName) == ["Slack", "Mail"])
        #expect(runner.canUndo)
        #expect(await runner.undo())
        #expect(shelf.parked.isEmpty, "Slack and Mail are both back")
    }

    // MARK: - The live hands

    /// In the test host there is no shelf and no desks: nothing is parked or
    /// saved, and focus runs on the engine it is given.
    @Test func theLiveHandsFocusOnTheirEngine() async {
        let engine = PomodoroEngine(history: nil)
        let hands = LiveActionHands(engine: engine)
        #expect(await hands.startFocus(minutes: 50, desk: nil))
        #expect(engine.isRunning && abs(engine.remaining - 3000) < 1, "the real clock has moved on a little")
        #expect(engine.config.focusMinutes == 25)
        hands.stopFocus()
        #expect(!engine.isRunning)
        #expect(hands.saveDesk(name: "Writing") == nil)
        #expect(hands.park(DraggedWindow(id: 1, frame: a)) == nil)
        #expect(!hands.bringBack(0))
    }

    /// Asked to focus while the timer waits in a break, it focuses.
    @Test func aFocusAskedInABreakIsAFocus() async {
        let engine = PomodoroEngine(config: PomodoroConfig(autoChain: false), history: nil)
        engine.skip()
        #expect(engine.phase == .shortBreak)
        await LiveActionHands(engine: engine).startFocus(minutes: nil, desk: nil)
        #expect(engine.phase == .focus && engine.isRunning)
        engine.stop()
    }

    /// Asked to focus while a break runs, it focuses, for the minutes asked.
    @Test func aFocusAskedInARunningBreakIsAFocus() async {
        let engine = PomodoroEngine(config: PomodoroConfig(autoChain: true), history: nil)
        #expect(engine.config.autoChain)
        engine.start()
        engine.skip()
        #expect(engine.phase == .shortBreak && engine.isRunning, "the break runs")
        #expect(await LiveActionHands(engine: engine).startFocus(minutes: 50, desk: nil))
        #expect(engine.phase == .focus && engine.isRunning && abs(engine.remaining - 3000) < 1)
        engine.stop()
    }

    /// A paused focus is still the user's focus: asked to focus, nothing
    /// starts over it, so the minutes it banked are kept; a request sees it
    /// as one in progress.
    @Test func aPausedFocusIsNotStartedOver() async {
        var clock = Date(timeIntervalSince1970: 0)
        let engine = PomodoroEngine(history: nil, now: { clock })
        engine.start()
        let id = engine.focusID
        clock += 10 * 60
        engine.pause()
        #expect(engine.focusInProgress, "paused, still in progress")
        #expect(await LiveActionHands(engine: engine).startFocus(minutes: 50, desk: nil) == false)
        #expect(engine.focusID == id && !engine.isRunning)
        #expect(abs(engine.elapsed - 600) < 1, "the ten minutes banked are kept")
        engine.stop()
        #expect(!engine.focusInProgress)
    }

    /// A focus already running is its own: nothing starts, so undo has
    /// nothing of Luna's to stop.
    @Test func aFocusAlreadyRunningIsNotTheRunsToUndo() async {
        let engine = PomodoroEngine(history: nil)
        engine.startFocus(minutes: 40)
        #expect(await LiveActionHands(engine: engine).startFocus(minutes: 10, desk: nil) == false)
        #expect(engine.isRunning && abs(engine.remaining - 2400) < 1, "the user's focus keeps its own length")
        engine.stop()

        let hands = Hands(); hands.focusBegins = false
        let runner = ActionRunner(hands: hands, pause: {})
        let result = await runner.run(ActionPlan(focus: .start(minutes: nil, desk: nil), lines: [], done: "Focusing."))
        #expect(!result.focusStarted && !runner.canUndo, "⌃⌥Z never stops a focus Luna didn't start")
    }

    // MARK: - How long the undo lasts

    /// Hours later, ⌃⌥Z is the user's again: the group's undo lasts
    /// `ActionRunner.lifetime`, checked as the key arrives.
    @Test func theGroupsUndoEndsWithItsLifetime() async {
        let hands = Hands(); var now = Date(timeIntervalSince1970: 1_000)
        let runner = ActionRunner(hands: hands, pause: {}, now: { now })
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b)], lines: [], done: ""))
        now += ActionRunner.lifetime - 1
        #expect(runner.canUndo)
        now += 2
        #expect(!runner.canUndo)
        hands.applied = []
        #expect(!(await runner.undo()) && hands.applied.isEmpty)
    }

    /// A window moved by hand since — no snap, so nothing heard — is not
    /// put back where it was before the run.
    @Test func aWindowMovedByHandEndsTheGroupsUndo() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        _ = await runner.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b), move("Xcode", 2, from: b, to: a)], lines: [], done: ""))
        hands.frames = [1: b, 2: a.insetBy(dx: 0.5, dy: 0.5)]
        #expect(runner.canUndo, "still where the run left them, give or take a point")
        hands.frames[2] = c
        #expect(!runner.canUndo)
        hands.applied = []
        #expect(!(await runner.undo()) && hands.applied.isEmpty)
    }

    /// Parked, brought back or taken from the Dock since: the run's places
    /// on the shelf are not what they were.
    @Test func aShelfChangeEndsTheUndoOfWhatWasParked() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        let w1 = WorldSnapshot.Window(pid: 5, windowID: 50, bundleId: nil, appName: "Slack", frame: a)
        _ = await runner.run(ActionPlan(park: [w1], lines: [], done: ""))
        #expect(runner.canUndo)
        hands.shelfChanges += 1
        #expect(!runner.canUndo)
        #expect(!(await runner.undo()) && hands.broughtBack.isEmpty)

        // A run that parked nothing does not care about the shelf.
        let moved = ActionRunner(hands: hands, pause: {})
        _ = await moved.run(ActionPlan(moves: [move("Safari", 1, from: a, to: b)], lines: [], done: ""))
        hands.shelfChanges += 1
        #expect(moved.canUndo)
    }

    /// The focus the run began, stopped or finished since — or another begun
    /// after it: undo stops nothing and puts no windows back.
    @Test func aFocusThatEndedEndsTheGroupsUndo() async {
        let hands = Hands()
        let runner = ActionRunner(hands: hands, pause: {})
        _ = await runner.run(ActionPlan(focus: .start(minutes: nil, desk: nil), lines: [], done: ""))
        #expect(runner.canUndo)
        hands.focusRun = nil
        #expect(!runner.canUndo, "stopped, or finished into a break")
        hands.focusRun = 7
        #expect(!runner.canUndo, "a focus of the user's since")
        #expect(!(await runner.undo()) && hands.focus.count == 1 && hands.restored == 0)
    }

    /// The engine numbers each focus: a pause keeps it, a stop, a finish or
    /// the next focus does not.
    @Test func theEngineNumbersEachFocus() {
        var clock = Date(timeIntervalSince1970: 0)
        let engine = PomodoroEngine(config: PomodoroConfig(autoChain: true), history: nil, now: { clock })
        #expect(engine.focusID == nil)
        engine.start()
        let first = engine.focusID
        #expect(first != nil)
        engine.pause()
        #expect(engine.focusID == first)
        engine.resume()
        #expect(engine.focusID == first)
        engine.stop()
        #expect(engine.focusID == nil)
        engine.start()
        #expect(engine.focusID != nil && engine.focusID != first)
        clock += 26 * 60
        engine.tick()
        #expect(engine.phase == .shortBreak && engine.focusID == nil, "finished into a break")
        engine.skip()
        #expect(engine.phase == .focus && engine.focusID != nil, "the next focus is a new one")
        engine.stop()
    }
}
