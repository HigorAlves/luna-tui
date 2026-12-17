import Testing
import AppKit
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// App rules, live on fakes: only apps with a rule are followed, a new
/// window is placed once its frame has settled, once and never again, on
/// the display the rule names, and a rule removed takes its observer with it.
@MainActor
@Suite(.serialized)
struct AppRulesControllerTests {

    private let rightThird = GridFrame(col: 16, row: 0, cols: 8, rows: 12)
    private let opened = CGRect(x: 200, y: 150, width: 700, height: 500)
    private let terminal = RunningApp(pid: 50, bundleId: "com.apple.Terminal")
    private let safari = RunningApp(pid: 60, bundleId: "com.apple.Safari")

    private func rule(_ bundle: String = "com.apple.Terminal", when: AppRule.When = .everyNewWindow,
                      display: AppRule.Display = .windowsOwn) -> AppRule {
        AppRule(bundleId: bundle, appName: "Terminal", target: .init(frame: rightThird, command: .rightThird),
                display: display, when: when)
    }

    private struct Placed: Equatable {
        var frame: GridFrame
        var window: DraggedWindow
        var display: Int?
    }

    private struct Rig {
        let controller: AppRulesController
        let watch: FakeWindowWatch
        let rules: Box<[AppRule]>
        let active: Box<Bool>
        let placed: Box<[Placed]>
        let slept: Box<[Duration]>
        /// Whether a mouse button is down, as `NSEvent.pressedMouseButtons` says.
        let mouse: Box<Bool>
    }

    private func make(_ rules: [AppRule], running: [RunningApp] = [],
                      displays: [String] = ["Built-in Retina Display"],
                      onSleep: @escaping @MainActor (Int) -> Void = { _ in }) -> Rig {
        let watch = FakeWindowWatch()
        watch.running = running
        let ruleBox = Box(rules), active = Box(true), mouse = Box(false)
        let placed = Box<[Placed]>([]), slept = Box<[Duration]>([])
        let controller = AppRulesController(
            rules: { ruleBox.value },
            active: { active.value },
            watch: watch,
            displayNames: { displays },
            apply: { frame, window, display in
                placed.value.append(Placed(frame: frame, window: window, display: display))
                return .applied(.init(rect: window.frame, frame: frame, screen: display ?? 0))
            },
            // At once: each check reads the next frame a window reports.
            sleep: { slept.value.append($0); onSleep(slept.value.count) },
            mouseDown: { mouse.value })
        controller.update()
        return Rig(controller: controller, watch: watch, rules: ruleBox, active: active, placed: placed, slept: slept,
                   mouse: mouse)
    }

    // MARK: - What it watches

    @Test func onlyAnAppWithARuleIsFollowed() {
        let rig = make([rule()], running: [terminal, safari])
        #expect(rig.watch.live(50).count == 1)
        #expect(rig.watch.live(50).first?.notifications == [kAXWindowCreatedNotification])
        #expect(rig.watch.live(60).isEmpty, "Safari has no rule")
        #expect(rig.watch.appObservers == 1, "launches and quits")

        rig.watch.launch(RunningApp(pid: 61, bundleId: "com.apple.Notes"))
        #expect(rig.watch.live(61).isEmpty)
    }

    @Test func withNoRulesNothingIsFollowed() {
        let rig = make([], running: [terminal])
        #expect(rig.watch.liveCount == 0)
    }

    @Test func aRuleRemovedTakesItsObserverWithIt() {
        let rig = make([rule()], running: [terminal])
        #expect(rig.watch.live(50).count == 1)
        rig.rules.value = []
        rig.controller.update()
        #expect(rig.watch.live(50).isEmpty)
        #expect(rig.watch.liveCount == 0, "the workspace too")
    }

    @Test func aRuleAddedForARunningAppFollowsIt() {
        let rig = make([], running: [terminal])
        rig.rules.value = [rule()]
        rig.controller.update()
        #expect(rig.watch.live(50).count == 1)
    }

    @Test func turnedOffItFollowsNothing() {
        let rig = make([rule()], running: [terminal])
        rig.active.value = false
        rig.controller.update()
        #expect(rig.watch.liveCount == 0)
    }

    @Test func aRuledAppLaunchingIsFollowedAndQuittingIsNot() {
        let rig = make([rule()])
        #expect(rig.watch.live(50).isEmpty)
        rig.watch.launch(terminal)
        #expect(rig.watch.live(50).count == 1)
        rig.watch.quit(50)
        #expect(rig.watch.live(50).isEmpty)
        #expect(rig.watch.appObservers == 1, "still listening for the next launch")
    }

    /// An app just launched often refuses an observer — its Accessibility
    /// is not up yet — so it is asked again shortly, and the windows it
    /// opened meanwhile are as new as the app.
    @Test func anObserverRefusedAtLaunchIsAskedForAgain() async {
        let rig = make([rule(when: .firstWindow)])
        rig.watch.refusesFor[50] = 2
        rig.watch.launch(terminal)
        #expect(rig.watch.live(50).isEmpty)
        let early = rig.watch.add(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.watch.live(50).count == 1, "the third time")
        #expect(rig.watch.asked[50] == 3)
        #expect(rig.placed.value.map(\.window.windowID) == [early.number], "the window it opened meanwhile")
        rig.watch.create(pid: 50, opened.offsetBy(dx: 30, dy: 30))
        await rig.controller.settle()
        #expect(rig.placed.value.count == 1, "a first-window rule: the second is left")
    }

    /// Asked a few times, a little longer apart each, then not again until
    /// the next launch or change of the rules — nothing keeps asking.
    @Test func anAppThatKeepsRefusingIsLeftUntilTheNextUpdate() async {
        let rig = make([rule()])
        rig.watch.refuses = [50]
        rig.watch.launch(terminal)
        await rig.controller.settle()
        let tries = rig.watch.asked[50] ?? 0
        #expect(tries == 1 + AppRulesController.retries.count)
        #expect(rig.slept.value == AppRulesController.retries)
        #expect(rig.watch.live(50).isEmpty)

        rig.watch.refuses = []
        rig.controller.update()
        await rig.controller.settle()
        #expect(rig.watch.live(50).count == 1)
    }

    /// The app quitting while it is asked again stops the asking.
    @Test func quittingStopsTheAsking() async {
        let rig = make([rule()])
        rig.watch.refuses = [50]
        rig.watch.launch(terminal)
        rig.watch.quit(50)
        await rig.controller.settle()
        #expect(rig.watch.asked[50] == 1)
    }

    // MARK: - Placing

    @Test func aFirstWindowRulePlacesTheFirstWindowOnly() async {
        let rig = make([rule(when: .firstWindow)])
        rig.watch.launch(terminal)
        let first = rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        rig.watch.create(pid: 50, opened.offsetBy(dx: 30, dy: 30))
        await rig.controller.settle()
        #expect(rig.placed.value == [Placed(frame: rightThird,
                                            window: DraggedWindow(id: 50, frame: opened, windowID: first.number),
                                            display: nil)])
    }

    @Test func anEveryWindowRulePlacesEach() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        rig.watch.create(pid: 50, opened)
        rig.watch.create(pid: 50, opened.offsetBy(dx: 30, dy: 30))
        await rig.controller.settle()
        #expect(rig.placed.value.count == 2)
        #expect(Set(rig.placed.value.compactMap(\.window.windowID)).count == 2)
    }

    /// An app running before the rule, or before Luna: its first window
    /// since launch came long ago.
    @Test func aFirstWindowRuleLeavesAnAppThatWasAlreadyRunning() async {
        let rig = make([rule(when: .firstWindow)], running: [terminal])
        rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
    }

    /// Relaunched, its first window is first again.
    @Test func quittingStartsTheFirstWindowOver() async {
        let rig = make([rule(when: .firstWindow)], running: [terminal])
        rig.watch.quit(50)
        rig.watch.launch(terminal)
        rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.count == 1)
    }

    /// The window already open when the launch is heard — before its
    /// observer could hear it — is new too.
    @Test func aWindowOpenAtLaunchIsPlaced() async {
        let rig = make([rule(when: .firstWindow)])
        rig.watch.add(pid: 50, opened)
        rig.watch.launch(terminal)
        await rig.controller.settle()
        #expect(rig.placed.value.count == 1)
    }

    @Test func aWindowIsNeverMovedTwice() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        let w = rig.watch.create(pid: 50, opened)
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        #expect(rig.placed.value.count == 1)
    }

    @Test func anAppWithoutARuleIsNeverPlaced() async {
        let rig = make([rule()], running: [terminal, safari])
        rig.watch.create(pid: 60, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
    }

    // MARK: - Waiting for the frame

    /// Placed once two checks 150 ms apart read the frame unchanged.
    @Test func itWaitsForTheFrameToSettle() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        let settled = CGRect(x: 240, y: 120, width: 800, height: 560)
        let w = rig.watch.add(pid: 50, settled)
        w.opening = [CGRect(x: 400, y: 300, width: 200, height: 150), CGRect(x: 300, y: 200, width: 600, height: 420)]
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        #expect(rig.placed.value.map(\.window.frame) == [settled])
        #expect(rig.slept.value.allSatisfy { $0 == .milliseconds(150) })
        // Opening, still opening, settled, the same, the same again.
        #expect(rig.slept.value.count == 4)
    }

    /// A window that never settles is placed after 1.5 s all the same.
    @Test func itWaitsNoLongerThanASecondAndAHalf() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        let w = rig.watch.add(pid: 50, opened)
        w.opening = (0..<20).map { CGRect(x: 100 + $0 * 10, y: 100, width: 600, height: 400) }
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        #expect(rig.placed.value.count == 1)
        #expect(rig.slept.value.count == 10, "ten checks, 150 ms apart")
    }

    @Test func aWindowClosedWhileOpeningIsLeftAlone() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        let w = rig.watch.add(pid: 50, opened)
        w.opening = [CGRect(x: 0, y: 0, width: 10, height: 10)]
        w.open = false
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
    }

    // MARK: - After a desk

    /// A desk opened Terminal and put its window where the desk has it,
    /// while the rule was still waiting for the frame to settle: the rule
    /// leaves it there.
    @Test func aWindowADeskPutBackIsNotMovedByARule() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        let w = rig.watch.create(pid: 50, opened)
        let deskPlace = CGRect(x: 0, y: 25, width: 1008, height: 944)
        w.frame = deskPlace
        rig.controller.placedElsewhere(pid: 50, bundleId: "com.apple.Terminal", at: deskPlace)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty, "nor later")
    }

    /// The desk was first — before the launch was heard — and the rule then
    /// meets a window it already knows was put somewhere.
    @Test func aWindowADeskPlacedBeforeTheRuleHeardOfItIsLeftAlone() async {
        let rig = make([rule(when: .firstWindow)])
        let deskPlace = CGRect(x: 0, y: 25, width: 1008, height: 944)
        rig.watch.add(pid: 50, deskPlace)
        rig.controller.placedElsewhere(pid: 50, bundleId: "com.apple.Terminal", at: deskPlace)
        rig.watch.launch(terminal)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
        let next = rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty, "the desk's window was the first: a first-window rule is done")
        _ = next
    }

    /// An app with no rule is nothing to remember.
    @Test func aDeskPlacingAnAppWithNoRuleKeepsNothing() async {
        let rig = make([rule()], running: [safari])
        rig.watch.add(pid: 60, opened)
        rig.controller.placedElsewhere(pid: 60, bundleId: "com.apple.Safari", at: opened)
        #expect(rig.controller.remembered == 0)
    }

    // MARK: - Only windows, and never under the pointer

    /// A sheet, a panel, a dialog is not a window a rule places — and does
    /// not take the first window's place: the window after it is first.
    @Test func onlyAStandardWindowIsPlaced() async {
        let rig = make([rule(when: .firstWindow)])
        rig.watch.launch(terminal)
        let panel = rig.watch.add(pid: 50, CGRect(x: 600, y: 400, width: 300, height: 200))
        panel.standard = false
        rig.watch.say(kAXWindowCreatedNotification, panel)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
        let window = rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.map(\.window.windowID) == [window.number])
    }

    /// A tab torn off into a window of its own opens under the held mouse:
    /// it is placed once the button is let go, within the time it is given.
    @Test func aWindowIsNotMovedWhileAMouseButtonIsHeld() async {
        var rig: Rig?
        rig = make([rule()], onSleep: { n in if n == 4 { rig?.mouse.value = false } })
        guard let rig else { return }
        rig.watch.launch(terminal)
        rig.mouse.value = true
        rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.count == 1)
        #expect(rig.slept.value.count == 5, "held for three checks, let go in the fourth wait, then the same twice")
    }

    /// Held for all of it: the window is the user's to put down, and it is
    /// left where they do — then, and later.
    @Test func aWindowHeldPastTheWaitIsLeftAlone() async {
        let rig = make([rule()])
        rig.watch.launch(terminal)
        rig.mouse.value = true
        let w = rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty)
        #expect(rig.slept.value.count == 10)
        rig.mouse.value = false
        rig.watch.say(kAXWindowCreatedNotification, w)
        await rig.controller.settle()
        #expect(rig.placed.value.isEmpty, "never moved later either")
    }

    // MARK: - The display

    @Test func aNamedDisplayIsWhereItLands() async {
        let rig = make([rule(display: .named("Studio Display"))],
                       displays: ["Built-in Retina Display", "Studio Display"])
        rig.watch.launch(terminal)
        rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.map(\.display) == [1])
    }

    @Test func aDisplayNotConnectedIsTheWindowsOwn() async {
        let rig = make([rule(display: .named("Studio Display"))])
        rig.watch.launch(terminal)
        rig.watch.create(pid: 50, opened)
        await rig.controller.settle()
        #expect(rig.placed.value.map(\.display) == [nil])
    }
}
