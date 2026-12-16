import Testing
import AppKit
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The island's window: one fixed transparent panel at the top of the screen,
/// which SwiftUI draws the island into and never resizes. What it costs while
/// nothing happens is pinned in `IdleCostTests`; this is the panel itself and
/// the monitors it listens through.
@MainActor
@Suite(.serialized)
struct IslandWindowTests {

    // MARK: - The panel

    /// The open spring (response 0.5, damping 0.72) overshoots by about 4 %. A
    /// panel exactly as tall as the tallest view cut the session's bottom
    /// corners flat for the few frames it spent past its height.
    @Test func thePanelHasRoomForTheOpenSpringsOvershoot() throws {
        let tallest = try #require(IslandConst.viewLayouts.values.map(\.height).max())
        #expect(IslandWindowController.panelSize.height >= tallest * 1.05)
        #expect(IslandWindowController.panelSize.width >= IslandConst.expandedWidth)
    }

    /// The tests run inside Luna.app, so the real panel is there to look at.
    private func livePanel() throws -> IslandPanel {
        try #require(NSApp.windows.compactMap { $0 as? IslandPanel }.first,
                     "the test host is Luna.app, which opens its island at launch")
    }

    @Test func thePanelIsBuiltAtThatSize() throws {
        #expect(try livePanel().frame.size == IslandWindowController.panelSize)
    }

    /// Hit-testing must follow the panel's real height, not a number that was
    /// once equal to it: the island hangs from the top edge.
    @Test func theIslandHangsFromTheTopOfThePanel() throws {
        let panel = try livePanel()
        let island = panel.currentIslandFrame(nw: panel.notchWidth, nh: panel.notchHeight)
        #expect(abs(island.maxY - panel.frame.height) < 0.01)
        #expect(abs(island.midX - panel.frame.width / 2) < 0.01)

        let controller = try #require(panel.windowController as? IslandWindowController)
        let topCentre = controller.windowToIsland(CGPoint(x: panel.frame.width / 2, y: panel.frame.height))
        #expect(topCentre == CGPoint(x: IslandConst.expandedWidth / 2, y: 0))
    }

    /// With the default sizing options every SwiftUI update re-measures the
    /// root's minimum, ideal and maximum sizes to keep constraints nobody
    /// uses. The hosting view is as large as the panel and stays that way.
    @Test func theHostingViewDoesNotMeasureItselfForAPanelThatNeverResizes() throws {
        let panel = try livePanel()
        let content = try #require(panel.contentView)
        let hosting = try #require(content.subviews.compactMap { $0 as? NSHostingView<IslandRootView> }.first)
        #expect(hosting.sizingOptions == [])
        #expect(hosting.frame == content.bounds, "the island is laid out in the whole panel, top centre")
    }

    // MARK: - A change of screens

    /// Nothing watched the displays, so the island stayed where the notch was
    /// at launch. Here the panel is left where a display that has gone would
    /// have left it, and the notification macOS posts puts it back — and hands
    /// the notch's size to `IslandState`, which the SwiftUI island draws from.
    @Test func aChangeOfScreensPutsTheIslandBackOnTheNotch() throws {
        let panel = try livePanel()
        guard !NSScreen.screens.isEmpty else { return }
        let placement = try #require(IslandPlacement(screens: IslandScreen.current))
        let state = IslandState.shared
        #expect(panel.frame == placement.panelFrame, "placed at launch by the same sum")

        panel.setFrame(placement.panelFrame.offsetBy(dx: -300, dy: -200), display: false)
        state.notchWidth = 1
        state.notchHeight = 1
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)

        #expect(panel.frame == placement.panelFrame)
        #expect(state.notchWidth == placement.notchWidth)
        #expect(state.notchHeight == placement.notchHeight)
        #expect(panel.notchWidth == placement.notchWidth)
        #expect(panel.notchHeight == placement.notchHeight)
    }

    /// The loop read `NSScreen.main!` on every tick. It now reads the screen
    /// the island was last placed on, and skips the tick while there is none.
    @Test func noTickForceUnwrapsAScreen() throws {
        let source = try LunaSources.islandWindowSource()
        #expect(source.contains("NSScreen.main!") == false)
    }

    // MARK: - Attach-drag ghost

    @Test func theGhostIsHeldByItsCentre() {
        #expect(IslandWindowController.ghostMove(from: .zero, pointer: CGPoint(x: 500, y: 400), size: 60)
                == CGPoint(x: 470, y: 370))
    }

    /// The drag's own events and the tick behind them both place the ghost;
    /// whichever comes second finds it there already and moves no window.
    @Test func theGhostIsNotMovedToWhereItAlreadyIs() {
        let pointer = CGPoint(x: 500, y: 400)
        let here = CGPoint(x: 470, y: 370)
        #expect(IslandWindowController.ghostMove(from: here, pointer: pointer, size: 60) == nil)
        #expect(IslandWindowController.ghostMove(from: here, pointer: CGPoint(x: 500.5, y: 400), size: 60)
                == CGPoint(x: 470.5, y: 370))
    }

    /// Moved from the 60 Hz tick alone, the ghost stepped behind the pointer on
    /// a 120 Hz display. The drag's events arrive as often as the pointer moves.
    @Test func theGhostFollowsTheDragsOwnEvents() throws {
        let source = try LunaSources.islandWindowSource()
        let monitor = try #require(source.range(of: "addLocalMonitorForEvents(matching: .leftMouseDragged)"))
        let body = source[monitor.upperBound...].prefix(700)
        #expect(body.contains("updateDragGhost()"))
    }

    // MARK: - The buddy pulled out

    /// A drag pulled out far enough that the ghost is up.
    private func pulledOut() -> IslandWindowController.AttachDrag {
        var drag = IslandWindowController.AttachDrag()
        drag.start = .zero
        _ = drag.pullsOut(to: NSPoint(x: 10, y: 0))
        return drag
    }

    private func shownPanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 20, height: 20),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.orderFrontRegardless()
        return panel
    }

    /// Reset before it was hidden, the drag lost its panels: the ghost stayed
    /// where the buddy was let go, still drawing, until Luna quit.
    @Test func endingTheDragClosesTheGhostAndItsOutline() {
        var drag = pulledOut()
        let ghost = shownPanel(), outline = shownPanel()
        drag.ghost = ghost
        drag.highlight = outline
        #expect(ghost.isVisible && outline.isVisible)

        drag.end()

        #expect(!ghost.isVisible)
        #expect(!outline.isVisible)
        #expect(drag.ghost == nil && drag.highlight == nil)
        #expect(!drag.active && !drag.underway)
    }

    /// Every end of the drag goes through `end()`: a bare reset drops the
    /// panels without closing them.
    @Test func theDragIsNeverResetAroundItsPanels() throws {
        let source = try LunaSources.islandWindowSource()
        let resets = source.components(separatedBy: "\n")
            .filter { $0.contains("attach = AttachDrag()") && !$0.contains("var attach") }
        #expect(resets.isEmpty, "\(resets)")
    }

    /// A release no monitor saw (a system gesture mid-drag) left the buddy out
    /// and the panel taking clicks. The poll loop reads the button instead.
    @Test func aReleaseNoMonitorSawDropsThePulledOutBuddy() {
        var drag = pulledOut()
        let held = drag.releaseMissed(buttonDown: true)
        #expect(!held)
        let released = drag.releaseMissed(buttonDown: false)
        #expect(released)
    }

    @Test func aPressThatNeverPulledOutIsForgottenOnceTheButtonIsUp() {
        var drag = IslandWindowController.AttachDrag()
        drag.start = .zero
        let held = drag.releaseMissed(buttonDown: true)
        #expect(!held)
        #expect(drag.underway)
        let released = drag.releaseMissed(buttonDown: false)
        #expect(!released)
        #expect(!drag.underway)
    }

    // MARK: - Global monitors

    /// A global monitor is called for every matching event in every app: each
    /// keystroke, each click. Its first statement is a cheap test or the
    /// synchronous hop to the main actor it is already on — never a `Task`,
    /// which is an allocation per event, system-wide.
    @Test func everyGlobalMonitorChecksBeforeItDoesAnything() throws {
        let source = try LunaSources.islandWindowSource()
        let lines = source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var monitors = 0
        for (index, line) in lines.enumerated() where line.contains("addGlobalMonitorForEvents(") {
            monitors += 1
            let first = lines[(index + 1)...].first { !$0.isEmpty && !$0.hasPrefix("//") } ?? ""
            #expect(first.hasPrefix("guard ") || first.hasPrefix("MainActor.assumeIsolated"),
                    "line \(index + 1): the monitor starts with `\(first)`")
        }
        #expect(monitors >= 4, "Escape, the hotkey, the attach-drag release and snapping")
    }

    // MARK: - The keys

    /// The keyboard palette and Fill the rest both take the island's keys.
    /// The first letting go late — its view replaced by the second's — must
    /// not take them from the second.
    @Test func aSecondTakerKeepsTheKeysWhenTheFirstLetsGoLate() {
        var keys = IslandKeys()
        let first = keys.take()
        let second = keys.take()
        #expect(!keys.holds(first) && keys.holds(second))
        let late = keys.release(first)
        #expect(!late, "the palette closing after Fill opened")
        #expect(keys.holds(second))
        let own = keys.release(second)
        #expect(own && !keys.holds(second))
        let again = keys.release(second)
        #expect(!again, "nothing left to let go")
    }

    @Test func lettingGoForWhoeverHasThemAlwaysWorks() {
        var keys = IslandKeys()
        let nobody = keys.release(nil)
        #expect(!nobody, "nobody has them")
        _ = keys.take()
        let anyone = keys.release(nil)
        #expect(anyone)
    }

    // MARK: - Attach-drag highlight

    /// Finding the window under the pointer copies the window server's whole
    /// list, and the answer only changes when the pointer goes somewhere.
    @Test func theHighlightLooksAgainOnlyOnceThePointerHasTravelled() {
        let last = CGPoint(x: 500, y: 400)
        #expect(IslandWindowController.highlightNeedsProbe(last: nil, pointer: last), "a new drag looks at once")
        #expect(!IslandWindowController.highlightNeedsProbe(last: last, pointer: last))
        #expect(!IslandWindowController.highlightNeedsProbe(last: last, pointer: CGPoint(x: 505, y: 404)))
        #expect(IslandWindowController.highlightNeedsProbe(last: last, pointer: CGPoint(x: 508, y: 400)))
        #expect(IslandWindowController.highlightNeedsProbe(last: last, pointer: CGPoint(x: 494, y: 394)))
    }

    private var repoRoot: String {
        // LunaTests/Views/IslandWindowTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }

    /// A session at work keeps the closed island out. One whose turn never
    /// said it ended — an interrupt, a compact by hand — must not keep it out
    /// for good.
    @Test func aBusyStateNobodyEndedStopsHoldingTheIsland() {
        let now = Date()
        for state in [BotState.working, .thinking, .searching, .approval, .question] {
            #expect(IslandWindowController.keepsTheIslandOut(state: state, lastActivity: now.addingTimeInterval(-90), now: now), "\(state)")
            #expect(!IslandWindowController.keepsTheIslandOut(state: state, lastActivity: now.addingTimeInterval(-HookServer.sessionIdleTimeout - 1), now: now),
                    "\(state): silent as long as a stale session")
        }
        for state in [BotState.idle, .finished, .error, .ratelimit] {
            #expect(!IslandWindowController.keepsTheIslandOut(state: state, lastActivity: now, now: now), "\(state)")
        }
    }

    /// Opened by the hotkey or the menu, the island must close again by
    /// itself: the state machine has to hear of it.
    @Test func openingFromOutsideTellsTheStateMachine() throws {
        let controller = try LunaSources.islandWindowSource()
        let open = try #require(controller.range(of: "func open(to view: IslandView) {"))
        #expect(controller[open.upperBound...].prefix(120).contains("fsm.openedElsewhere(hovering: wasInIsland)"))
        #expect(controller.contains("self.open(to: .overview)"), "the hotkey")
        #expect(controller.contains("host.open(to: .prompt)"), "a window dropped on the buddy")
        let delegate = try String(contentsOfFile: LunaSources.path("AppDelegate.swift"), encoding: .utf8)
        #expect(delegate.contains("islandController?.open(to: .overview)"), "the menu")
    }

}
