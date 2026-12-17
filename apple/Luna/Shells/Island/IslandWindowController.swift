import AppKit
import LunaDesign
import SwiftUI
import BuddyEngine

/// The island's window and everything the pointer does to it: where it hangs,
/// when it lets clicks through, hovering, clicking, slapping and dragging the
/// buddy, Escape and the shortcut. `IslandStateMachine` decides when it opens
/// and closes; this carries the decisions out and feeds it the pointer.
@MainActor
final class IslandWindowController: NSWindowController {
    /// Whether a click is in one of Luna's own windows that snapping takes.
    static func isOwnSnappable(_ window: NSWindow) -> Bool {
        #if APPSTORE
        false
        #else
        OwnWindows.snappable(window)
        #endif
    }


    private(set) var islandPanel: IslandPanel!
    /// What the island works with (`IslandServices`): the app's own objects unless a caller hands in others.
    private(set) var services: IslandServices!
    var state: IslandState { services.state }
    private var s: IslandServices { services }

    /// Decides when the island opens, closes and hides.
    let fsm = IslandStateMachine()

    /// Whether the last tick found the pointer on the island.
    var wasInIsland = false
    /// The input loop's rate and timer (`PointerPoll`).
    private let poll = PointerPoll()
    /// A view that takes the keys while it shows — the keyboard palette, Fill
    /// the rest — what tells it the panel lost them, and which taker holds
    /// them now (`takeKeys`).
    private let keyGate = KeyGate()

    /// A press on the island, waiting for its release to count as a click.
    var pendingIslandClick = false
    /// That press was on the closed island's right ear, the rung.
    var pressOnRung = false
    /// When the last press on the island was: a view it opens is the user's.
    var lastPressAt: CFTimeInterval?
    /// How long after a press a view coming up counts as opened by it.
    static let clickOpensFor: CFTimeInterval = 1.5
    /// The click that opens the island now was on the rung.
    var clickedRung = false
    /// The collaborators the controller fronts: the buddy pulled out of the
    /// island, the pointer on the buddy (petting, slaps, dizzy), what the island
    /// hears from outside its window, and the snapping hand-offs.
    private(set) lazy var drag = BuddyDrag(host: self)
    private(set) lazy var petting = BuddyPetting(host: self)
    private lazy var monitors = IslandMonitors(host: self)
    private lazy var snapWiring = IslandSnapWiring(host: self)
    private lazy var focusWiring = IslandFocusWiring(host: self)
    private lazy var dropZone = IslandDropZone(host: self)

    /// Other apps' windows under the pointer: the attach-drag's and snapping's.
    let windows = WindowLookup.live

    /// The notch's size as `place` last measured it.
    private(set) var notchW = IslandConst.notchWidth
    private(set) var notchH = IslandConst.notchHeight
    /// The screen the island hangs from, as last placed; nil while there is none.
    private var screenFrame: CGRect?

    /// The panel never resizes. It is as tall as the tallest view plus the open
    /// spring's overshoot: `Motion.open` (0.5 s, bounce 0.28) goes about 4 %
    /// past its target, and at exactly the session's 320 the island's bottom
    /// corners were cut flat for the frames it spent beyond it.
    nonisolated static let panelSize = CGSize(width: 900, height: 344)

    /// The buddy drag's pieces, kept on the controller for the callers and tests that name them here.
    typealias AttachDrag = BuddyDrag.AttachDrag
    nonisolated static func ghostMove(from origin: CGPoint, pointer: CGPoint, size: CGFloat) -> CGPoint? {
        BuddyDrag.ghostMove(from: origin, pointer: pointer, size: size)
    }
    nonisolated static func highlightNeedsProbe(last: CGPoint?, pointer: CGPoint) -> Bool {
        BuddyDrag.highlightNeedsProbe(last: last, pointer: pointer)
    }

    /// The app's island, on the app's own objects. Written out rather than left to a default on
    /// `init(services:)`: given a bare `IslandWindowController()`, Swift prefers the `init()` this
    /// class inherits from NSObject over one with a defaulted argument, and that one builds a
    /// controller with no panel.
    convenience init() {
        self.init(services: IslandServices())
    }

    convenience init(services: IslandServices) {
        // Launched with no screen at all, the panel waits at the origin and
        // the first change of screens places it.
        let placement = IslandPlacement(screens: IslandScreen.current)
        let panel = IslandPanel(frame: placement?.panelFrame ?? NSRect(origin: .zero, size: Self.panelSize))
        self.init(window: panel)
        self.services = services
        islandPanel = panel
        place(placement)
        setupPanel()
    }

    // MARK: - Screens

    /// A display plugged in or pulled out, the lid shut beside an external one,
    /// a new resolution: each moves the notch, resizes it or takes it away, and
    /// nothing else tells the island. Its frame and the notch's size were worked
    /// out once at launch, so it stayed where the notch used to be.
    private func watchScreens() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(IslandPlacement(screens: IslandScreen.current)) }
        }
    }

    /// Hangs the panel from the notch and tells everyone how large the notch
    /// is: the controller's own hit-testing, the panel, and through `IslandState`
    /// the SwiftUI island and the scenes.
    private func place(_ placement: IslandPlacement?) {
        guard let placement else {
            // No screen left. The panel stays where it was and the poll loop
            // skips its ticks until a screen comes back.
            screenFrame = nil
            return
        }
        screenFrame = placement.screenFrame
        notchW = placement.notchWidth
        notchH = placement.notchHeight
        islandPanel.notchWidth  = notchW
        islandPanel.notchHeight = notchH
        if islandPanel.frame != placement.panelFrame {
            islandPanel.setFrame(placement.panelFrame, display: true)
        }
        // Most changes of screens leave the notch as it was: a write of the
        // same value would still redraw everything that reads it.
        if state.notchWidth != notchW { state.notchWidth = notchW }
        if state.notchHeight != notchH { state.notchHeight = notchH }
        if state.hasCamera != placement.hasCamera { state.hasCamera = placement.hasCamera }
    }

    private func setupPanel() {
        let size = islandPanel.contentRect(forFrameRect: islandPanel.frame).size
        // The island and the drop target side by side in one container, as
        // AppKit recommends, rather than one inside the other.
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]
        container.addSubview(islandView(size: size))
        // Above the island but invisible to clicks (its hitTest is nil): AppKit
        // hands dragging events to a registered view whatever it covers.
        container.addSubview(dropZone.target(size: size))
        islandPanel.contentView = container

        startPolling()
        startKeyMonitor()
        monitors.startOutsideClickMonitor()
        wireFSM()
        watchScreens()

        // Makes the panel key whenever the chat or a writing view becomes active
        // (a nonactivatingPanel never auto-becomes key, but TextField needs it).
        observe { [weak self] in
            guard let self else { return }
            if KeyHandback.typedInto.contains(self.state.view) { self.islandPanel.makeKey() }
        }

        // Ask Luna, in both builds: its flow, its footprints and its keys end
        // when another view takes the island or it closes.
        observe { [weak self] in
            guard let self else { return }
            self.s.ask.islandShows(self.state.view, open: self.state.mode == .expanded)
        }

        // The two Settings dials that name FSM delays.
        observe { [weak self] in
            guard let self else { return }
            self.fsm.applySettings(autoClose: self.state.autoCloseInterval,
                                   absence: self.state.absenceInterval)
        }

        // Settings owns the Pomodoro shape; the engine owns running the timer.
        observe { [weak self] in
            guard let self else { return }
            self.s.pomodoro.config = self.state.pomodoroConfig
        }

        // Scenes: an open island with nothing to show is where idle life plays.
        observe { [weak self] in
            guard let self else { return }
            self.s.scenes.islandChanged(mode: self.state.mode, view: self.state.view)
        }
        self.s.scenes.start()

        focusWiring.wirePomodoro()
        focusWiring.wireFocusKeys()
        wireSnapping()
    }

    /// The SwiftUI island, filling the panel.
    private func islandView(size: CGSize) -> NSView {
        let hosting = NSHostingView(rootView: IslandRootView(fsm: fsm))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        // The panel never resizes, so nothing reads the root's intrinsic size.
        // With the default options every SwiftUI update re-measures its
        // minimum, ideal and maximum to keep constraints nobody uses.
        hosting.sizingOptions = []
        return hosting
    }

    private func wireSnapping() {
        // The App Store build cannot move another app's window: no snapping is
        // wired there, and the decks' keys are taken as before only where it is.
        guard self.s.snap.isAvailable else { return }
        snapWiring.wire()
        wireDecks()
        snapWiring.wireTail()
    }

    /// The Inbox and the Chat take their keys through the island, and hear when their view shows.
    private func wireDecks() {
        // The Inbox: its keys while it shows (an unasked one's once the
        // pointer comes to it), and its own close after Inbox zero.
        self.s.inbox.attach(island: InboxDeck.Island(
            close: { [weak self] in
                // esc on the Inbox, Inbox zero's end, esc on a docked card.
                guard let self, self.state.mode == .expanded,
                      [.inbox, .inboxZero, .session].contains(self.state.view) else { return }
                self.collapse()
            },
            takeKeys: { [weak self] handle, lost in self?.takeKeys(withRepeats: handle, lost: lost) ?? 0 },
            releaseKeys: { [weak self] owner in self?.releaseKeys(owner) },
            show: { [weak self] view in self?.state.setView(view) },
            clickedJustNow: { [weak self] in
                guard let self, let at = self.lastPressAt else { return false }
                return CACurrentMediaTime() - at < Self.clickOpensFor
            },
            showsNow: { [weak self] in
                guard let self else { return (.overview, false) }
                return (self.state.view, self.state.mode == .expanded)
            }))
        observe { [weak self] in
            guard let self else { return }
            self.s.inbox.islandShows(self.state.view, open: self.state.mode == .expanded)
        }
        // The chat's 1–3, ⌘N and ⏎ on a DO line, only while it shows.
        self.s.chat.attach(island: ChatDeck.Island(
            takeKeys: { [weak self] handle, lost in self?.takeKeys(withRepeats: handle, lost: lost) ?? 0 },
            releaseKeys: { [weak self] owner in self?.releaseKeys(owner) }))
        observe { [weak self] in
            guard let self else { return }
            self.s.chat.islandShows(self.state.view, open: self.state.mode == .expanded)
        }
    }

    /// Gives the island the keys: the panel becomes key — a non-activating
    /// panel, so the app in front stays in front — and a local monitor hands
    /// each key to `handle`, swallowing the ones it takes. `lost` runs if the
    /// panel stops being key first: a click in another app. The monitor and
    /// the observer exist only between this and `releaseKeys`.
    ///
    /// The keyboard palette's keys and Fill the rest's 1–4 go through here.
    /// One taker at a time: a second takes them from the first, and the
    /// owner returned is what gives them back, so the first letting go late
    /// — its view replaced — does not take them from the second.
    @discardableResult
    func takeKeys(_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool,
                  lost: (@MainActor () -> Void)? = nil) -> Int {
        takeKeys(withRepeats: { code, modifiers, _ in handle(code, modifiers) }, lost: lost)
    }

    /// The same, telling a held key's repeats apart: Ask's ⏎ says yes once.
    @discardableResult
    func takeKeys(withRepeats handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags, Bool) -> Bool,
                  lost: (@MainActor () -> Void)? = nil) -> Int {
        keyGate.take(panel: islandPanel, handle: handle, lost: lost)
    }

    /// Whether `owner` still holds the keys (`KeyGate`).
    func holdsKeys(_ owner: Int) -> Bool { keyGate.holds(owner) }

    /// Whether the island's panel has the keyboard now: the user typing in
    /// the chat, not back in their app.
    var hasKeyboard: Bool { islandPanel.isKeyWindow }

    /// Takes the keys back from `takeKeys`: from `owner` only, if it still
    /// has them, or from whoever does — and the keyboard goes back to the
    /// app in front unless something takes it again at once.
    func releaseKeys(_ owner: Int? = nil) {
        guard keyGate.release(owner) else { return }
        handBackKeyboardSoon()
    }

    /// On the next turn — a taker that follows at once, Fill after the
    /// keyboard palette, has the keys by then — the panel lets go of the
    /// keyboard if nothing wants it (`KeyHandback`).
    ///
    /// A key window cannot be told to resign: `resignKey()` only announces
    /// that it did. The panel never activates Luna, so the app in front is
    /// still the active one and asking it to activate changes nothing.
    /// Ordered out, the panel stops being key and macOS hands the keyboard
    /// back to that app's own key window; ordered straight back in, in the
    /// same turn, without being made key.
    private func handBackKeyboardSoon() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard KeyHandback.action(panelIsKey: self.islandPanel.isKeyWindow, keysHeld: self.keyGate.held,
                                     mode: self.state.mode, view: self.state.view,
                                     tabClicked: IslandTabClick.take()) == .letGo else { return }
            self.islandPanel.orderOut(nil)
            self.islandPanel.orderFrontRegardless()
        }
    }

    /// Runs `body` now and again on every main-actor turn after any `@Observable`
    /// property it read has changed.
    ///
    /// Replaces the `state.$view.sink` Combine subscriptions: `IslandState` is
    /// `@Observable` now and has no publishers. `withObservationTracking`'s
    /// `onChange` fires *before* the write lands, so `body` must re-run on the
    /// next turn rather than inside `onChange` — which is also where the
    /// observation has to be re-registered, since it is one-shot.
    /// (`Observations`, the async-sequence form, is macOS 27+.)
    func observe(_ body: @escaping @MainActor () -> Void) {
        withObservationTracking {
            body()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe(body) }
        }
    }

    /// Whether a session gives the closed island something to say. A state
    /// can be left busy by a turn that never said it ended — an interrupt, a
    /// compact by hand — so one silent for as long as a stale session no
    /// longer counts, or the island would never hide again.
    nonisolated static func keepsTheIslandOut(state: BotState, lastActivity: Date, now: Date) -> Bool {
        let busy: Set<BotState> = [.working, .thinking, .searching, .approval, .question]
        return busy.contains(state) && now.timeIntervalSince(lastActivity) < HookServer.sessionIdleTimeout
    }

    /// Opens the island from outside its state machine — the hotkey, the
    /// menu, a window dropped on the buddy — and tells the machine. Without
    /// that it still believes the island closed or hidden: the pointer
    /// arriving would close it again, and it would never close by itself.
    func open(to view: IslandView) {
        expand(to: view)
        fsm.openedElsewhere(hovering: wasInIsland)
    }

    // MARK: - The state machine

    private func wireFSM() {
        fsm.holdsOpen = { [weak self] in
            guard let me = self else { return false }
            let state = me.state
            // Quiet focus holds requests off the notch: they hold nothing open.
            let held = !me.s.focus.holdsRequests && (state.pendingApproval != nil || state.pendingQuestion != nil)
            return state.isPinned || held
                // A polish or a take in the notch waits for the user's key, not the idle timer.
                || (state.view == .write && me.s.writing.session != nil)
                || (state.view == .speak && me.s.speak.isActive)
                // The keyboard palette waits for its keys.
                || me.s.snap.holdsIsland
                // Ask listens, reads, asks or shows a plan: it waits for the user.
                || me.s.ask.holdsIsland
                // The Inbox has the keys, or Inbox zero counts down to its own close.
                || me.s.inbox.holdsIsland
        }
        fsm.holdsCompact = { [weak self] in
            guard let me = self else { return false }
            let state = me.state
            let now = Date()
            return state.pendingApproval != nil || state.pendingQuestion != nil
                // The focus timer's bubble shows beside the closed island only.
                || me.s.pomodoro.isRunning
                || state.tasks.contains { Self.keepsTheIslandOut(state: $0.state, lastActivity: $0.lastActivity, now: now) }
        }
        fsm.onTransition = { [weak self] from, to in
            self?.carryOut(from: from, to: to)
        }
        // The greeting's canvas says when its last frame has played.
        NotificationCenter.default.addObserver(
            forName: .greetComplete, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fsm.greetComplete() }
        }
    }

    /// Makes the island what the state machine has just decided.
    private func carryOut(from: IslandStateMachine.State, to: IslandStateMachine.State) {
        switch to {
        case .hidden:
            setMode(.hidden)
        case .compact:
            if from == .greeting {
                // The greeting folds its canvas away first, then the island closes.
                NotificationCenter.default.post(name: .greetingInterrupt, object: nil)
            } else if from == .hidden {
                self.s.sounds.play("peek")
            }
            // The mode and the view change in the same turn, so the
            // island sees one change and closes once.
            setMode(.compact)
            if from == .greeting { state.setView(defaultView()) }
        case .home:
            // A click opened it: on the parked rung, onto the shelf.
            let rungClicked = clickedRung
            clickedRung = false
            expand(to: Self.clickOpens(currentRung(), onRightEar: rungClicked, home: defaultView()))
        case .greeting:
            expand(to: .greeting)
        }
        // With the pointer elsewhere, the next delay — closing, hiding — starts now.
        if to == .compact || to == .home, !wasInIsland { fsm.mouseLeft() }
    }

    // MARK: - Input polling loop (60 Hz visible, 10 Hz hidden or closed at rest)

    /// How often the input loop needs to run in a given island mode
    /// (`PointerPoll.pollInterval`, the one place that decides).
    nonisolated static func pollInterval(for mode: IslandMode, pointerStill: Bool = false) -> TimeInterval {
        PointerPoll.pollInterval(for: mode, pointerStill: pointerStill)
    }

    private func startPolling() {
        // Re-arms the loop at the other rate when the island shows or hides.
        observe { [weak self] in
            guard let self else { return }
            // `frameTimer == nil` is the first run, where pollMode and state.mode
            // are both .hidden and the rate comparison alone would arm nothing.
            if !self.poll.isArmed || self.state.mode != self.poll.mode {
                self.schedulePolling(for: self.state.mode)
            }
        }
    }

    private func schedulePolling(for mode: IslandMode) {
        poll.schedule(for: mode) { [weak self] in self?.pollFrame() }
    }

    /// Steps the loop down once the pointer gives it nothing to follow, and back
    /// up on the first tick that sees it move or a button go down.
    func updatePollRate(pointer: NSPoint, buttonDown: Bool) {
        // Whatever is followed per tick keeps the loop at full rate, whether or
        // not the pointer moves: the drag ghost, a window on its way to the notch.
        let busy = buttonDown || drag.attach.underway
            || (self.s.snap.session?.phase ?? .idle) != .idle
        poll.update(pointer: pointer, busy: busy) { [weak self] in
            guard let self else { return }
            self.schedulePolling(for: self.poll.mode)
        }
    }

    private func pollFrame() {
        // No screen — the lid shut with nothing plugged in, the displays
        // half-way through a change — is no notch to hover over: the tick is
        // skipped until `place` has a screen again.
        guard let panel = window as? IslandPanel, let screenFrame else { return }

        let mouse = NSEvent.mouseLocation
        let buttons = NSEvent.pressedMouseButtons
        updatePollRate(pointer: mouse, buttonDown: buttons != 0)

        // A release neither monitor saw (a system gesture mid-drag) would
        // leave the buddy out and the panel taking clicks: scenes end their
        // carry the same way (`SceneDirector`).
        if drag.attach.releaseMissed(buttonDown: buttons & 1 == 1) { drag.dropBuddy() }

        // The pointer in the panel's own space (y up from its bottom), and
        // whether it is on the island, with a few points of grace around it.
        let local = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
        let inIsland = IslandOutsideClick.onIsland(local, island: panel.currentIslandFrame(nw: notchW, nh: notchH))

        // Clicks reach the island only over it, or while the buddy is being
        // pulled out; everywhere else they go to the app below.
        let takesClicks = inIsland || drag.attach.underway
        if panel.ignoresMouseEvents == takesClicks {
            panel.ignoresMouseEvents = !takesClicks
            if takesClicks, let content = panel.contentView { panel.invalidateCursorRects(for: content) }
        }

        // Where the buddy's eyes look: the pointer from the island's screen's
        // top-left. From the screen's top edge, not its height: the two
        // differ on a screen that does not sit on the desktop's baseline.
        let seen = CGPoint(x: mouse.x - screenFrame.minX, y: screenFrame.maxY - mouse.y)
        let last = state.mousePosition
        if abs(seen.x - last.x) > 1 || abs(seen.y - last.y) > 1 { state.mousePosition = seen }

        // Arriving on the island, and leaving it, are the state machine's to act on.
        switch (wasInIsland, inIsland) {
        case (false, true) where !drag.attach.active:
            // A greeting being watched stays until the pointer goes.
            if fsm.state == .greeting { NotificationCenter.default.post(name: .greetingHover, object: nil) }
            fsm.mouseEntered()
            // An Inbox that opened unasked takes its keys only now.
            self.s.inbox.pointerArrived()
            // Someone is here: an absence ends (Home's Digest line).
            state.digest.pointer(true)
        case (true, false):
            fsm.mouseLeft()
            state.digest.pointer(false)
        default:
            break
        }
        wasInIsland = inIsland

        // Snapping listens even while hidden: the whole gesture starts with a
        // window being dragged towards a notch that is not showing anything yet.
        if self.s.snap.isEnabled, let session = self.s.snap.session {
            if buttons & 1 == 1 {
                session.mouseDragged(at: mouse)
            } else if session.phase != .idle, session.window?.id == Int(ProcessInfo.processInfo.processIdentifier) {
                // Luna's own window: AppKit's title-bar drag can keep the
                // release from any monitor, so the button let go is the release.
                session.mouseUp(at: mouse)
            }
            self.s.snap.pollPresentation()
        }

        // Everything below needs a visible island. While hidden, the hover check
        // above is the whole job — this is the other half of the 10 Hz step-down.
        guard state.mode != .hidden else { return }

        let onBuddy = state.mode == .expanded && state.stateOverride == nil && isBotHit(local)
        petting.pet(onBuddy: onBuddy, pointer: mouse)

        // The ghost buddy follows the drag's own events; this is the fallback for a
        // drag whose events stop reaching the panel. The window highlight
        // looks again as the pointer travels.
        if drag.attach.active {
            drag.updateDragGhost()
            drag.updateWindowHighlight()
        }
    }

    // MARK: - Opening and closing

    /// Says what mode the island is in; it does not animate it. The island
    /// draws itself from the mode and the view together and moves between
    /// them in one transaction of its own (`IslandContainer.follow`), which
    /// picks the curve. An animation started here as well covered the mode
    /// and not the view, with a curve that was a copy of the island's.
    func setMode(_ mode: IslandMode) {
        let leaving = state.mode
        guard mode != leaving else { return }
        state.setMode(mode)
        if mode == .expanded {
            self.s.sounds.play("open")
        } else if leaving == .expanded {
            self.s.sounds.play("close")
            // A pin holds the island open; once it is closed there is nothing left to hold.
            state.isPinned = false
            // A tab kept the keyboard while it stayed open: closed, it goes back.
            handBackKeyboardSoon()
        }
    }

    /// Shows `view`, opening the island if it is not open.
    func expand(to view: IslandView) {
        state.setView(view)
        if state.mode != .expanded { setMode(.expanded) }
    }

    /// Closes the island from outside the state machine — Escape, OK, a sent
    /// email — and tells the machine, which starts counting towards hiding.
    func collapse() {
        state.isPinned = false
        setMode(.compact)
        fsm.closedElsewhere(hovering: wasInIsland)
        // The chat, a palette or Fill may have had the keyboard: it goes back.
        handBackKeyboardSoon()
    }

    // MARK: - Keys, the mouse, and other parts of the app

    private func startKeyMonitor() {
        monitors.startKeyMonitor()
        monitors.listenToTheApp()
        monitors.listenToThePointer()

        // Three slaps in a row: the buddy is dizzy for a moment.
        state.buddy.onDizzy = { [weak self] in self?.petting.handleDizzy() }
        // The shortcut that opens the island: bound only while it is on.
        self.s.hotkey.onFire = { [weak self] in
            guard let self, self.state.mode == .hidden || self.state.mode == .compact else { return }
            self.open(to: .overview)
            // The user's own opening: they are back (Home's Digest line).
            self.state.digest.looked()
        }
        observe { [weak self] in
            guard let self else { return }
            self.s.hotkey.bind(self.state.hotkeyEnabled
                ? KeyboardShortcut(keyCode: self.state.hotkeyCode,
                                   modifiers: NSEvent.ModifierFlags(rawValue: self.state.hotkeyFlags))
                : nil)
        }

        // The last other app in front is the one a chat's window context comes from.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.state.lastExternalApp = app }
        }
    }

    // MARK: - Geometry

    /// A point in the panel (AppKit's, y up from its bottom) in the open
    /// island's own space: y down from its top, x from its left edge. The
    /// island hangs from the panel's top centre.
    func windowToIsland(_ point: CGPoint) -> CGPoint {
        let panel = window?.frame.size ?? Self.panelSize
        return CGPoint(x: point.x - (panel.width - IslandConst.expandedWidth) / 2, y: panel.height - point.y)
    }

    /// Whether `point`, in the panel, is on the buddy: within the round of
    /// its canvas, wherever the current view puts it.
    func isBotHit(_ point: CGPoint) -> Bool {
        let panel = window?.frame.size ?? Self.panelSize
        let (width, height) = islandSize(mode: state.mode, view: state.view, progress: state.uploadProgress,
                                         nw: notchW, nh: notchH)
        let (x, y, diameter, _) = botPosition(mode: state.mode, view: state.view, islandW: width, islandH: height,
                                              uploadProgress: state.uploadProgress)
        // The canvas is the body's diameter / 0.6; its centre, from the island's top-left.
        let centre = CGPoint(x: (panel.width - width) / 2 + x, y: panel.height - y)
        return hypot(point.x - centre.x, point.y - centre.y) <= diameter / 0.6 / 2
    }

    /// The rung the closed island shows now.
    private func currentRung() -> CompactRung {
        CompactRung.pick(state.compactRungInputs(focusRunning: self.s.pomodoro.isRunning,
                                                 parked: self.s.snap.shelf?.count ?? 0, now: Date()))
    }

    /// Whether `point`, in the panel, is on the closed island's right ear —
    /// the rung. The closed island is the notch and an ear either side
    /// (`IslandConst.earWidth`), centred in the panel (`islandSize`).
    nonisolated static func isOnRightEar(_ point: CGPoint, panelWidth: CGFloat, notchWidth: CGFloat) -> Bool {
        let ear = IslandConst.earWidth, island = notchWidth + 2 * ear
        let left = (panelWidth - island) / 2
        return point.x >= left + notchWidth + ear && point.x <= left + island
    }

    /// What a click on the closed island opens: what the rung under it
    /// counts (`CompactRung.opens`), else Home.
    nonisolated static func clickOpens(_ rung: CompactRung, onRightEar: Bool, home: IslandView) -> IslandView {
        (onRightEar ? rung.opens : nil) ?? home
    }

    /// Home, or its empty face when no session runs.
    func defaultView() -> IslandView {
        state.tasks.isEmpty ? .empty : .overview
    }

    // MARK: - The notch

    /// The screen with a notch, if any is connected.
    static func notchScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
    }

    /// The notch is the gap AppKit leaves between the two auxiliary menu-bar
    /// areas. Only a notched display reports those areas; everywhere else both
    /// are nil, and the old `frame.width - 0` arithmetic handed back the entire
    /// screen — on a 5120pt ultra-wide the island became a full-screen-width
    /// black bar with the buddy parked ~2,280pt outside the 720pt panel. The guard
    /// is therefore on the auxiliary areas existing, not on the result being
    /// positive, which was true for every screen ever made.
    nonisolated static func notchWidth(screenWidth: CGFloat,
                                       auxLeft: CGFloat?,
                                       auxRight: CGFloat?) -> CGFloat {
        guard let auxLeft, let auxRight else { return IslandConst.notchWidth }
        let w = screenWidth - (auxLeft + auxRight)
        return w > 0 ? w : IslandConst.notchWidth
    }

    nonisolated static func notchHeight(safeAreaTop: CGFloat) -> CGFloat {
        safeAreaTop > 0 ? safeAreaTop : IslandConst.notchHeight
    }
}
