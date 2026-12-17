import CoreGraphics
import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A press off the open island closes it (`IslandOutsideClick`), as Esc
/// does: the island is a glance, and the user clicking their app is done
/// with it. Never what is closed or pinned, never a press on the island,
/// never mid-gesture, never what waits on a key or a file of theirs.
@Suite
struct IslandOutsideClickTests {

    private func closes(mode: IslandMode = .expanded, view: IslandView = .overview, onIsland: Bool = false,
                        pinned: Bool = false, buddyCarried: Bool = false, snapDragging: Bool = false,
                        askBusy: Bool = false, speakActive: Bool = false, greeting: Bool = false,
                        inboxWaitsForPointer: Bool = false, fileDragOver: Bool = false,
                        chatTakeListening: Bool = false) -> Bool {
        IslandOutsideClick.closes(.init(mode: mode, view: view, pressOnIsland: onIsland, pinned: pinned,
                                        buddyCarried: buddyCarried, snapDragging: snapDragging,
                                        askBusy: askBusy, speakActive: speakActive, greeting: greeting,
                                        inboxWaitsForPointer: inboxWaitsForPointer, fileDragOver: fileDragOver,
                                        chatTakeListening: chatTakeListening))
    }

    // MARK: - Closes

    /// Home and every tab, Settings, the cards, Fill, the shelf, Writing,
    /// capture: a glance, put away by a click elsewhere.
    @Test func aPressOffTheOpenIslandClosesIt() {
        let views: [IslandView] = [.overview, .empty, .inbox, .inboxZero, .plan, .claude, .session, .pomodoro,
                                   .prompt, .conversation, .settings, .finished, .error, .note, .sessionDone, .confused,
                                   .integration, .askDone, .ask, .snapFill, .parked, .snapping, .write, .coach, .speak,
                                   .capture, .upload, .scene]
        for view in views { #expect(closes(view: view), "\(view)") }
    }

    /// The Inbox with an approval up closes like any tab: closing answers
    /// nothing. `collapse()` → `InboxDeck.islandShows(open: false)` →
    /// `ended()` only gives the keys back; the request stays in
    /// `HookServer`'s queue, in "N need you", the tab's dot and the rung,
    /// as with Esc.
    /// A polish in the notch ends with the click away, as the floating card's
    /// does: closing the island alone left its session and key monitor up,
    /// and a later ↩ typed in Chat ran Replace on it.
    @Test func aPressOffAPolishInTheNotchEndsThePolish() {
        func inputs(_ view: IslandView, live: Bool, pinned: Bool = false) -> IslandOutsideClick.Inputs {
            var i = IslandOutsideClick.Inputs(mode: .expanded, view: view, pressOnIsland: false, pinned: pinned)
            i.polishLive = live
            return i
        }
        #expect(IslandOutsideClick.endsPolish(inputs(.write, live: true)))
        #expect(!IslandOutsideClick.endsPolish(inputs(.write, live: false)))
        #expect(!IslandOutsideClick.endsPolish(inputs(.prompt, live: true)))
        #expect(!IslandOutsideClick.endsPolish(inputs(.write, live: true, pinned: true)))
    }

    @Test func anInboxTheUserCameToClosesAndItsRequestStaysQueued() {
        #expect(closes(view: .inbox, inboxWaitsForPointer: false))
    }

    /// Ask asking its question, or showing its plan, is cancelled by a
    /// click away (`AskController.keysLost` does the same): nothing moves,
    /// `confirm()` is never called.
    @Test func askAskingOrPreviewingCloses() {
        let plan = ActionPlan(lines: ["Safari → left half"], done: "Safari, left half.")
        #expect(!IslandOutsideClick.askHolds(.preview(plan, others: false)))
        #expect(!IslandOutsideClick.askHolds(.asking(AskQuestion(title: "?", options: [], request: LunaRequest()))))
        #expect(!IslandOutsideClick.askHolds(.done(line: "Done.", undoable: true, canSave: false)))
        #expect(!IslandOutsideClick.askHolds(.idle))
        #expect(closes(view: .ask, askBusy: false))
    }

    /// The Drop tab clicked open with no file on its way is a tab.
    @Test func theDropTabWithNoFileOverItCloses() {
        #expect(closes(view: .upload, fileDragOver: false))
    }

    // MARK: - Never closes

    @Test(arguments: [IslandMode.compact, .hidden])
    func nothingClosedClosesAgain(_ mode: IslandMode) {
        #expect(!closes(mode: mode))
        #expect(!closes(mode: mode, view: .plan))
    }

    @Test func aPinnedIslandStays() {
        #expect(!closes(pinned: true))
    }

    /// A press on the island is the island's own: the 60 Hz click-through
    /// toggle can lag, so a press on its edge may reach the monitor too.
    @Test func aPressOnTheIslandIsNotOutside() {
        #expect(!closes(onIsland: true))
        #expect(!closes(view: .inbox, onIsland: true))
    }

    /// The same rect test as the poll loop: the island and 6 points of grace.
    @Test func theIslandsEdgeHasTheGraceThePollLoopGivesIt() {
        let island = CGRect(x: 100, y: 50, width: 200, height: 40)
        #expect(IslandOutsideClick.grace == 6)
        #expect(IslandOutsideClick.onIsland(CGPoint(x: 150, y: 70), island: island))
        #expect(IslandOutsideClick.onIsland(CGPoint(x: 95, y: 70), island: island), "within the grace")
        #expect(IslandOutsideClick.onIsland(CGPoint(x: 305, y: 45), island: island), "the corner's grace")
        #expect(!IslandOutsideClick.onIsland(CGPoint(x: 93, y: 70), island: island), "past it")
        #expect(!IslandOutsideClick.onIsland(CGPoint(x: 150, y: 97), island: island))
    }

    /// The buddy pulled out, on its way to a window: the press is the drag's.
    @Test func theBuddyCarriedKeepsItOpen() {
        #expect(!closes(buddyCarried: true))
    }

    /// A window dragged towards the notch is snapping's gesture.
    @Test func aSnappingDragKeepsItOpen() {
        #expect(!closes(view: .snapping, snapDragging: true))
        #expect(!closes(snapDragging: true))
    }

    /// Only a window that moved is a drag: every press on a window starts
    /// snapping's tracking, and that alone must not keep the island open.
    @Test func onlyAnArmedOrPresentingSnapIsADrag() {
        #expect(!IslandOutsideClick.snapDrags(.idle))
        #expect(!IslandOutsideClick.snapDrags(.tracking))
        #expect(IslandOutsideClick.snapDrags(.armed))
        #expect(IslandOutsideClick.snapDrags(.presenting))
    }

    /// Ask with the mic held, the model thinking or a plan being applied:
    /// a press then is no dismissal (`AskController.keysLost`'s rule).
    @Test func askListeningThinkingOrRunningStays() {
        let plan = ActionPlan(lines: ["Safari → left half"], done: "Safari, left half.")
        #expect(IslandOutsideClick.askHolds(.listening(settled: "put", volatile: "safari")))
        #expect(IslandOutsideClick.askHolds(.thinking(heard: "put safari left")))
        #expect(IslandOutsideClick.askHolds(.running(plan)))
        #expect(!closes(view: .ask, askBusy: true))
    }

    /// Chat with a take typing into its field (Talk held, ⌃⌥A in Chat, the
    /// chat's mic): a press then cuts nothing. A typed message being read
    /// still lets Chat close, as before.
    @Test func chatWithATakeListeningStays() {
        #expect(!closes(view: .prompt, chatTakeListening: true))
        #expect(!closes(view: .conversation, chatTakeListening: true))
        #expect(closes(view: .prompt, askBusy: true))
        #expect(closes(view: .overview, chatTakeListening: true), "only Chat's take")
    }

    /// Speak's mic live: the key is held, the take is still being said.
    @Test func speakWithTheMicLiveStays() {
        #expect(!closes(view: .speak, speakActive: true))
    }

    /// The greeting ends by itself, or as the pointer leaves.
    @Test func theGreetingStays() {
        #expect(!closes(view: .greeting, greeting: true))
        #expect(!closes(view: .overview, greeting: true))
    }

    /// An Inbox that opened unasked, before the pointer came to it: a click
    /// the user was already making in their app as the card came up is no
    /// answer and no dismissal.
    @Test func anUnaskedInboxThePointerHasNotReachedStays() {
        #expect(!closes(view: .inbox, inboxWaitsForPointer: true))
        #expect(!closes(view: .inboxZero, inboxWaitsForPointer: true))
    }

    /// A dropped file waiting on the user, going up, or an email to send:
    /// they hold the user's file, so they stay.
    @Test func aDroppedFileWaitingOrGoingUpStays() {
        for view in [IslandView.choose, .uploading, .mail] { #expect(!closes(view: view), "\(view)") }
    }

    @Test func aFileDraggedOverStays() {
        #expect(!closes(view: .upload, fileDragOver: true))
    }

    // MARK: - Wiring

    /// The controller listens for a press only while the island is open
    /// (nothing while closed or hidden: `IdleCostTests`), and asks the
    /// decision before closing.
    @Test func theControllerListensOnlyWhileOpenAndAsksTheDecision() throws {
        // startOutsideClickMonitor lives in IslandMonitors; the controller calls it.
        let source = try LunaSources.islandWindowSource()
        let start = try #require(source.range(of: "func startOutsideClickMonitor("))
        let end = source.range(of: "\n    private func ", range: start.upperBound..<source.endIndex)?.lowerBound
            ?? source.endIndex
        let body = String(source[start.upperBound..<end])
        #expect(body.contains("observe {"))
        #expect(body.contains("state.mode == .expanded"))
        #expect(body.contains("NSEvent.removeMonitor"))
        #expect(body.contains("addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown])"))
        #expect(body.contains("IslandOutsideClick.closes("))
        #expect(body.contains("collapse()"))
        #expect(source.contains("startOutsideClickMonitor()"), "called")
    }
}
