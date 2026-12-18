import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The island's panel takes the keyboard for the keyboard palette, Fill the
/// rest, the shelf and the chat. When they let go, the keyboard goes back to
/// the app in front — unless something still wants it.
@Suite
struct KeyHandbackTests {

    private func action(key: Bool = true, held: Bool = false, mode: IslandMode = .compact,
                        view: IslandView = .overview, tabClicked: Bool = false) -> KeyHandback.Action {
        KeyHandback.action(panelIsKey: key, keysHeld: held, mode: mode, view: view, tabClicked: tabClicked)
    }

    @Test func theIslandClosedAfterThePaletteGivesTheKeyboardBack() {
        #expect(action() == .letGo)
        #expect(action(mode: .hidden) == .letGo)
        #expect(action(mode: .hidden, tabClicked: true) == .letGo)
    }

    /// A clickable Fill, open after a shortcut's snap: it took no keys, so
    /// the panel has none to keep.
    @Test func anIslandOpenOnSomethingThatTakesNoKeysGivesItBack() {
        #expect(action(mode: .expanded, view: .snapFill) == .letGo)
        #expect(action(mode: .expanded, view: .snapping) == .letGo)
    }

    /// The user clicking another tab, leaving the Inbox (or Chat, or Focus),
    /// lets go of its keys while the island stays open: handing the keyboard
    /// back then would order the panel out and in under their eyes, a blink.
    /// It keeps the keyboard until the island closes, which gives it back.
    @Test(arguments: [IslandView.overview, .empty, .inbox, .plan, .claude, .session, .sessionDone, .pomodoro])
    func aTabTheUserClickedKeepsItUntilTheIslandCloses(_ view: IslandView) {
        #expect(action(mode: .expanded, view: view, tabClicked: true) == .keep)
        #expect(action(mode: .compact, view: view, tabClicked: true) == .letGo, "closed, it goes back")
    }

    /// The view changing by itself — the Inbox putting a card away, a held
    /// request's release, a session's done view — lets go at once: kept, the
    /// keyboard stayed Luna's until the island closed (forever with
    /// auto-close off), and typing went nowhere.
    @Test(arguments: [IslandView.overview, .empty, .inbox, .plan, .claude, .session, .sessionDone, .pomodoro])
    func aViewThatChangedByItselfGivesItBack(_ view: IslandView) {
        #expect(action(mode: .expanded, view: view) == .letGo)
    }

    /// The click is read once: the next handback is the click's, the one
    /// after it is not.
    @MainActor
    @Test(.tags(.serial)) func theTabClickIsReadOnce() {
        IslandTabClick.note(now: 100)
        #expect(IslandTabClick.take(now: 100.2))
        #expect(!IslandTabClick.take(now: 100.3), "forgotten once read")
        IslandTabClick.note(now: 100)
        #expect(!IslandTabClick.take(now: 102), "a click long ago is not this switch's")
    }

    /// The palette let go and Fill took the keys at once: they stay.
    @Test func anotherTakerHoldingTheKeysKeepsThem() {
        #expect(action(held: true, mode: .expanded, view: .snapFill) == .keep)
    }

    /// The chat and Writing are typed into: their field keeps the keyboard.
    @Test(arguments: [IslandView.prompt, .write, .speak, .coach])
    func aViewTypedIntoKeepsIt(_ view: IslandView) {
        #expect(action(mode: .expanded, view: view) == .keep)
        #expect(action(mode: .compact, view: view) == .letGo, "closed, it is typed into no more")
    }

    /// The user clicked into their app already: nothing to give back.
    @Test func aPanelThatIsNoLongerKeyHasNothingToGiveBack() {
        #expect(action(key: false) == .keep)
    }

    /// Ask takes the keys while it shows and has no field: let go of, the
    /// keyboard goes back to the app whose windows it moved.
    @Test(arguments: [IslandView.ask, .askDone])
    func askGivesTheKeyboardBack(_ view: IslandView) {
        #expect(action(mode: .expanded, view: view) == .letGo)
        #expect(!KeyHandback.typedInto.contains(view))
    }
}

/// Which keys reach the island's takers (`IslandKeyGate`): only what is typed
/// into the panel while it has the keyboard, and the Focus tab's only on it.
@Suite
struct IslandKeyGateTests {
    @Test func onlyWhatIsTypedIntoTheIsland() {
        #expect(IslandKeyGate.reaches(eventInPanel: true, panelIsKey: true))
        #expect(!IslandKeyGate.reaches(eventInPanel: false, panelIsKey: true), "Luna's window's composer")
        #expect(!IslandKeyGate.reaches(eventInPanel: true, panelIsKey: false), "the keyboard went elsewhere")
    }

    /// Space pauses a focus and ↩ starts one (and, with Meanwhile on, an
    /// agent's run): never from a key typed anywhere but the open Focus tab.
    @Test func theFocusTabsKeysOnlyOnTheFocusTab() {
        #expect(IslandKeyGate.focusKeys(panelIsKey: true, mode: .expanded, view: .pomodoro))
        #expect(!IslandKeyGate.focusKeys(panelIsKey: false, mode: .expanded, view: .pomodoro))
        #expect(!IslandKeyGate.focusKeys(panelIsKey: true, mode: .compact, view: .pomodoro))
        #expect(!IslandKeyGate.focusKeys(panelIsKey: true, mode: .expanded, view: .overview))
    }
}

/// How a held request's card comes up (`HookServer.inboxArrival`): never
/// over a view being typed into, where a ↩ would land on Allow, nor away
/// from the session that asks, where it docks.
@Suite
struct InboxArrivalTests {
    @Test(arguments: [IslandMode.hidden, .compact])
    func aClosedIslandOpensOnTheCard(_ mode: IslandMode) {
        #expect(HookServer.inboxArrival(mode: mode, view: .prompt, viewingAsker: false) == .open)
    }

    @Test(arguments: [IslandView.prompt, .conversation, .write, .speak, .coach, .capture, .ask])
    func aViewBeingTypedIntoIsNotTakenOver(_ view: IslandView) {
        #expect(HookServer.inboxArrival(mode: .expanded, view: view, viewingAsker: false) == .waits)
    }

    @Test func theAskingSessionOpenKeepsItsViewAndDocksTheCard() {
        #expect(HookServer.inboxArrival(mode: .expanded, view: .session, viewingAsker: true) == .waits)
        #expect(HookServer.inboxArrival(mode: .expanded, view: .session, viewingAsker: false) == .takeOver)
    }

    @Test(arguments: [IslandView.overview, .empty, .claude, .plan, .pomodoro, .inbox, .inboxZero, .settings])
    func anyOtherOpenViewIsTakenOver(_ view: IslandView) {
        #expect(HookServer.inboxArrival(mode: .expanded, view: view, viewingAsker: false) == .takeOver)
    }
}
