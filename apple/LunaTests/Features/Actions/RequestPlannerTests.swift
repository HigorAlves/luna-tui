import Testing
import CoreGraphics
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

struct RequestPlannerTests {
    // One 1440×900 display (y-down usable area under the menu bar), a second to its right.
    let main = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let side = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let writing = UUID()

    func window(_ app: String, pid: pid_t, id: CGWindowID, _ frame: CGRect) -> WorldSnapshot.Window {
        .init(pid: pid, windowID: id, bundleId: "b.\(app)", appName: app, frame: frame)
    }
    func desk(_ name: String, slot: Int, id: UUID = UUID()) -> DeskSummary {
        DeskSummary(id: id, name: name, slot: slot, apps: [], displays: [[]], windowCount: 0,
                    displayShape: "", openMissingApps: false, offerOnConnect: false)
    }
    var world: WorldSnapshot {
        WorldSnapshot(windows: [window("Safari", pid: 1, id: 10, CGRect(x: 100, y: 100, width: 900, height: 700)),
                                window("Xcode", pid: 2, id: 20, CGRect(x: 300, y: 80, width: 1000, height: 760)),
                                window("Mail", pid: 3, id: 30, CGRect(x: 1600, y: 100, width: 800, height: 600))],
                      displays: [main, side],
                      desks: [desk("Writing", slot: 1, id: writing)],
                      padding: 10, canMoveWindows: true)
    }

    // MARK: - Arrange

    @Test func arrangeAsksHowWithFourChoices() throws {
        guard case .ask(let q) = RequestPlanner.plan(LunaRequest(intent: .arrange), world: world) else { Issue.record("no question"); return }
        #expect(q.title == "How should I arrange them?")
        #expect(q.options.map(\.name) == ["One in front", "Even grid", "Side by side", "Writing"])
        #expect(q.options.map(\.id) == [1, 2, 3, 4])
        #expect(q.options[2].answer.style == .sideBySide)
        #expect(q.hint == "Or say how")
        #expect(q.request == LunaRequest(intent: .arrange))
    }

    @Test func theFirstDeskIsTheOneOnTheLowestKey() throws {
        var w = world
        w.desks = [desk("Unkeyed", slot: 0), desk("Review", slot: 3), desk("Reading", slot: 2)]
        guard case .ask(let q) = RequestPlanner.plan(LunaRequest(intent: .arrange), world: w) else { Issue.record("no question"); return }
        #expect(q.options.last?.name == "Reading")
        w.desks = []
        guard case .ask(let none) = RequestPlanner.plan(LunaRequest(intent: .arrange), world: w) else { Issue.record("no question"); return }
        #expect(none.options.map(\.id) == [1, 2, 3])
        #expect(none.hint == "Or say how")
    }

    @Test func sideBySideMovesTheTwoInFrontOnThisDisplay() throws {
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .arrange, style: .sideBySide), world: world)
        else { Issue.record("no plan"); return }
        #expect(p.moves.map(\.window.appName) == ["Safari", "Xcode"], "Mail is on the other display")
        #expect(p.moves[0].to == WindowGrid.rect(GridFrame(col: 0, row: 0, cols: 12, rows: 12), in: main, padding: 10))
        #expect(p.moves[1].to == WindowGrid.rect(GridFrame(col: 12, row: 0, cols: 12, rows: 12), in: main, padding: 10))
        #expect(p.lines == ["Safari → left half", "Xcode → right half"])
        #expect(p.done == "2 windows, side by side.")
    }

    @Test func anArrangementPlacesAtMostNine() throws {
        let many = (0..<12).map { window("App\($0)", pid: pid_t(100 + $0), id: CGWindowID(100 + $0),
                                         CGRect(x: 100, y: 100, width: 400, height: 300)) }
        var w = world; w.windows = many
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .arrange, style: .evenGrid), world: w)
        else { Issue.record("no plan"); return }
        #expect(p.moves.count == ArrangeStyles.most)
        #expect(p.moves.map(\.to) == ArrangeStyles.rects(.evenGrid, count: 9, usable: main, padding: 10))
    }

    @Test func aWindowAlreadyThereIsNotMoved() throws {
        var w = world
        w.windows[0].frame = WindowGrid.rect(GridFrame(col: 0, row: 0, cols: 12, rows: 12), in: main, padding: 10)
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .arrange, style: .sideBySide), world: w)
        else { Issue.record("no plan"); return }
        #expect(p.moves.map(\.window.appName) == ["Xcode"])
        #expect(p.done == "2 windows, side by side.")
    }

    @Test func anAnsweredDeskPutsThatDeskBack() throws {
        var w = world
        let move = PlannedMove(window: w.windows[0], to: CGRect(x: 0, y: 25, width: 720, height: 875))
        w.deskMoves = [writing: [move]]
        let asked = LunaRequest(intent: .arrange)
        guard case .ask(let q) = RequestPlanner.plan(asked, world: w) else { Issue.record("no question"); return }
        guard case .plan(let p) = RequestPlanner.plan(asked.merging(q.options[3].answer), world: w)
        else { Issue.record("no plan"); return }
        #expect(p.moves == [move])
        #expect(p.lines == ["Safari → left half"])
        #expect(p.done == "Writing is back.")
    }

    // MARK: - Snap and other display

    @Test func snapAsksForWhatIsMissing() {
        guard case .ask(let which) = RequestPlanner.plan(LunaRequest(intent: .snap, zone: .left), world: world) else { return #expect(Bool(false)) }
        #expect(which.options.map(\.name) == ["Safari", "Xcode", "Mail"])
        #expect(which.title == "Which window?")
        guard case .ask(let whereTo) = RequestPlanner.plan(LunaRequest(intent: .snap, app: "Xcode"), world: world) else { return #expect(Bool(false)) }
        #expect(whereTo.options.count == 4)
        #expect(whereTo.options.allSatisfy { $0.answer.zone != nil })
    }

    @Test func snapMovesTheAppsFrontWindowOnItsOwnDisplay() throws {
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .snap, app: "Mail", zone: .right), world: world)
        else { Issue.record("no plan"); return }
        #expect(p.moves.map(\.window.windowID) == [30])
        #expect(p.moves[0].to == WindowGrid.rect(GridFrame(col: 12, row: 0, cols: 12, rows: 12), in: side, padding: 10))
        #expect(p.lines == ["Mail → right half"])
    }

    @Test func aThirdOnAPortraitDisplayIsARow() throws {
        let tall = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let w = WorldSnapshot(windows: [window("Notes", pid: 4, id: 40, CGRect(x: 100, y: 100, width: 500, height: 500))],
                              displays: [tall], desks: [], padding: 0, canMoveWindows: true)
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .snap, app: "notes", zone: .leftThird), world: w)
        else { Issue.record("no plan"); return }
        #expect(p.moves[0].to == WindowGrid.rect(GridFrame(col: 0, row: 0, cols: 24, rows: 4), in: tall))
    }

    @Test func theOtherDisplayNeedsTwo() throws {
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .otherDisplay, app: "Safari"), world: world)
        else { Issue.record("no plan"); return }
        #expect(p.moves.count == 1 && side.contains(p.moves[0].to))
        var one = world; one.displays = [main]
        #expect(RequestPlanner.plan(LunaRequest(intent: .otherDisplay, app: "Safari"), world: one) == .nothing("There's only one display."))
    }

    // MARK: - Desks, parking, focus

    @Test func deskParkAndBringBack() throws {
        guard case .ask(let which) = RequestPlanner.plan(LunaRequest(intent: .putBackDesk), world: world) else { return #expect(Bool(false)) }
        #expect(which.options.map(\.name) == ["Writing"])

        guard case .plan(let park) = RequestPlanner.plan(LunaRequest(intent: .park, apps: ["Mail"]), world: world)
        else { Issue.record("no park"); return }
        #expect(park.park.map(\.appName) == ["Mail"] && park.lines == ["Mail → parked"])

        var w = world; w.parked = [.init(ticket: 4, appName: "Slack"), .init(ticket: 7, appName: "Notes")]
        guard case .plan(let back) = RequestPlanner.plan(LunaRequest(intent: .bringBack, apps: ["Notes"]), world: w)
        else { Issue.record("no bring back"); return }
        #expect(back.bringBack == [7] && back.lines == ["Notes → back"], "named by its ticket, not its place")

        guard case .plan(let save) = RequestPlanner.plan(LunaRequest(intent: .saveDesk), world: world)
        else { Issue.record("no save"); return }
        #expect(save.saveDesk == .some(nil))
    }

    @Test func focusChecksWhatIsRunning() throws {
        guard case .plan(let start) = RequestPlanner.plan(LunaRequest(intent: .startFocus, desk: "Writing"), world: world)
        else { Issue.record("no focus"); return }
        #expect(start.focus == .start(minutes: nil, desk: writing))
        #expect(RequestPlanner.plan(LunaRequest(intent: .stopFocus), world: world) == .nothing("No focus is running."))
        var w = world; w.focusRunning = true
        #expect(RequestPlanner.plan(LunaRequest(intent: .startFocus), world: w) == .nothing("A focus is already running."))
        guard case .plan(let stop) = RequestPlanner.plan(LunaRequest(intent: .stopFocus), world: w)
        else { Issue.record("no stop"); return }
        #expect(stop.focus == .stop)
    }

    // MARK: - Refusals

    @Test func neverDoesWhatOnlyTheUserDoes() {
        for kind in LunaRequest.Forbidden.allCases {
            guard case .refuse(let r) = RequestPlanner.plan(LunaRequest(intent: .forbidden, forbidden: kind), world: world)
            else { Issue.record("\(kind) was not refused"); continue }
            #expect(!r.message.isEmpty && !r.whereToDoIt.isEmpty)
        }
        #expect(RequestPlanner.plan(LunaRequest(intent: .forbidden, forbidden: .approve), world: world)
                == .refuse(Refusal(message: "I don't approve Claude Code's requests.",
                                   whereToDoIt: "Approve it in the notch, with your own click.")))
        #expect(RequestPlanner.plan(LunaRequest(intent: .question), world: world) == .chat)
    }

    @Test func withoutAccessibilityOnlyFocusIsPlanned() {
        var w = world; w.canMoveWindows = false
        if case .plan = RequestPlanner.plan(LunaRequest(intent: .arrange, style: .evenGrid), world: w) { Issue.record("moved without permission") }
        #expect(RequestPlanner.plan(LunaRequest(intent: .snap, app: "Safari", zone: .left), world: w)
                == .refuse(Refusal(message: "Luna needs Accessibility to move windows.", whereToDoIt: "Settings → Snapping.")))
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .startFocus, minutes: 50), world: w) else { return #expect(Bool(false)) }
        #expect(p.focus == .start(minutes: 50, desk: nil))
        #expect(p.lines == ["Focus · 50 min"])
    }

    /// Snapping off, focus puts no desk out (`FocusDesk`): the preview
    /// names none.
    @Test func withSnappingOffAFocusNamesNoDesk() {
        var w = world; w.snappingOn = false
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .startFocus, desk: "Writing"), world: w)
        else { return #expect(Bool(false)) }
        #expect(p.focus == .start(minutes: nil, desk: nil))
        #expect(p.lines == ["Focus"])
    }

    @Test func theAppStoreBuildSaysWhy() {
        var w = world; w.canMoveWindows = false; w.appStore = true
        guard case .refuse(let r) = RequestPlanner.plan(LunaRequest(intent: .park, apps: ["Mail"]), world: w)
        else { Issue.record("not refused"); return }
        #expect(r.message == "Moving windows needs Luna's direct build.")
    }

    // MARK: - Lines and words

    @Test func aSecondWindowOfOneAppIsNumbered() throws {
        var w = world
        w.windows.insert(window("Safari", pid: 1, id: 11, CGRect(x: 200, y: 200, width: 600, height: 500)), at: 1)
        guard case .plan(let p) = RequestPlanner.plan(LunaRequest(intent: .arrange, style: .evenGrid), world: w)
        else { Issue.record("no plan"); return }
        #expect(p.lines == ["Safari → left third", "Safari 2 → center third", "Xcode → right third"])
        #expect(p.done == "3 windows, even grid.")
    }

    @Test func aWindowHasNoTitleToKeep() {
        let fields = Mirror(reflecting: world.windows[0]).children.compactMap(\.label)
        #expect(Set(fields) == ["pid", "windowID", "bundleId", "appName", "frame"])
    }

    @Test func framesInWords() {
        #expect(PlanWords.describe(GridFrame(col: 0, row: 0, cols: 12, rows: 12)) == "left half")
        #expect(PlanWords.describe(GridFrame(col: 16, row: 0, cols: 8, rows: 6)) == "top right")
        #expect(PlanWords.describe(GridFrame(col: 5, row: 0, cols: 14, rows: 12)) == "wide center")
        #expect(PlanWords.describe(GridFrame(col: 0, row: 8, cols: 24, rows: 4)) == "bottom")
        #expect(PlanWords.describe(GridFrame(col: 9, row: 4, cols: 6, rows: 4)) == "center")
    }

    @Test func aWorldIsBuiltFromTheWindowList() {
        let listed = [CandidateWindow(pid: 1, windowID: 1, bundleId: "a", ownerName: "Safari", bounds: .init(x: 0, y: 0, width: 10, height: 10), layer: 0),
                      CandidateWindow(pid: 2, windowID: 2, bundleId: nil, ownerName: "Dock", bounds: .zero, layer: 20),
                      CandidateWindow(pid: 3, windowID: 3, bundleId: nil, ownerName: "Helper", bounds: .zero, layer: 0, isRegularApp: false)]
        let w = WorldSnapshot(candidates: listed, displays: [main], desks: [], padding: 0, canMoveWindows: true)
        #expect(w.windows.map(\.appName) == ["Safari"])
        #expect(w.frontDisplay == main)
        #expect(world.windows(on: side).map(\.appName) == ["Mail"])
    }
}
