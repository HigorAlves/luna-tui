import AppKit
import BuddyEngine
import LunaDesign

/// What the island hears from outside its own window: Escape and presses in
/// other apps while it is open, what the rest of Luna asks of it, and the
/// press, drag and release on the island itself. Every monitor is installed
/// only while it is needed (`IdleCostTests`).
@MainActor
final class IslandMonitors {
    private unowned let host: IslandWindowController
    private var state: IslandState { host.state }
    private var s: IslandServices { host.services }
    private var keyMonitor: Any?
    /// A press in another app, heard only while the island is open.
    private var outsideClickMonitor: Any?

    init(host: IslandWindowController) { self.host = host }

    /// Escape closes the open island; installed only while it is open.
    func startKeyMonitor() {
        // Escape only matters while the island is open, so the monitor — a
        // callback for every keystroke in every app — exists only then.
        host.observe { [weak self] in
            guard let self else { return }
            guard self.state.mode == .expanded else {
                if let monitor = self.keyMonitor { NSEvent.removeMonitor(monitor) }
                self.keyMonitor = nil
                return
            }
            guard self.keyMonitor == nil else { return }
            self.keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                // Monitors are delivered on the main thread: assumeIsolated
                // states that, where a Task would allocate per keystroke.
                MainActor.assumeIsolated {
                    guard let self, self.state.mode == .expanded, !self.state.isPinned else { return }
                    self.host.collapse()
                }
            }
        }
    }

    /// A press in another app closes the open island, as Escape does, unless
    /// `IslandOutsideClick` says it stays. Global, so it hears only other
    /// apps' presses (the island's own and Luna's windows' are local), and
    /// installed only while the island is open: nothing while closed or
    /// hidden, no polling. On the press alone: a drag that ends outside never
    /// counts. Closing answers nothing: a waiting approval or question stays
    /// queued (`collapse()` only gives the keys back).
    func startOutsideClickMonitor() {
        host.observe { [weak self] in
            guard let self else { return }
            guard self.state.mode == .expanded else {
                if let monitor = self.outsideClickMonitor { NSEvent.removeMonitor(monitor) }
                self.outsideClickMonitor = nil
                return
            }
            guard self.outsideClickMonitor == nil else { return }
            self.outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state.mode == .expanded else { return }
                    let inputs = self.outsideClickInputs(at: NSEvent.mouseLocation)
                    // A polish's close closes the notch itself (`WritingController.dismiss`).
                    if IslandOutsideClick.endsPolish(inputs) { self.s.writing.close() }
                    else if IslandOutsideClick.closes(inputs) { self.host.collapse() }
                }
            }
        }
    }

    /// What `IslandOutsideClick` reads for a press at `mouse` (screen points).
    private func outsideClickInputs(at mouse: NSPoint) -> IslandOutsideClick.Inputs {
        var onIsland = false
        if let panel = host.window as? IslandPanel {
            // The panel's own space, as the poll loop has it.
            let local = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
            onIsland = IslandOutsideClick.onIsland(local, island: panel.currentIslandFrame(nw: host.notchW, nh: host.notchH))
        }
        return IslandOutsideClick.Inputs(
            mode: state.mode, view: state.view, pressOnIsland: onIsland, pinned: state.isPinned,
            buddyCarried: host.drag.attach.underway,
            snapDragging: IslandOutsideClick.snapDrags(self.s.snap.session?.phase ?? .idle),
            askBusy: IslandOutsideClick.askHolds(self.s.ask.phase),
            speakActive: self.s.speak.isActive,
            greeting: host.fsm.state == .greeting,
            inboxWaitsForPointer: self.s.inbox.waitsForPointer,
            fileDragOver: state.fileDragOver,
            chatTakeListening: self.s.ask.chatTakeListening,
            polishLive: self.s.writing.session != nil)
    }

    /// What the rest of Luna asks of the island: a session's alert opens it,
    /// its other events let it peek out, and a view's OK closes it.
    func listenToTheApp() {
        let center = NotificationCenter.default
        center.addObserver(forName: .hookExpand, object: nil, queue: .main) { [weak self] note in
            guard let view = note.object as? IslandView else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                // Not the user's opening: an Inbox it opens waits for the
                // pointer before it takes the keys (`InboxDeck`).
                if view == .inbox { self.s.inbox.openedUnasked() }
                self.host.expand(to: view)
                // Opened without a click: the FSM must know, or nothing ever
                // closes it.
                self.host.fsm.openedElsewhere(hovering: self.host.wasInIsland)
            }
        }
        center.addObserver(forName: .hookReveal, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.host.fsm.reveal() }
        }
        center.addObserver(forName: .islandCollapse, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.host.collapse() }
        }
    }

    /// A press on the island: a click opens it, a press on the buddy slaps it
    /// (open) or, dragged, pulls it out to drop on a window. Local monitors,
    /// called synchronously so the poll loop never sees half a gesture, and a
    /// global release for a drag that ends outside the panel.
    func listenToThePointer() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.pressed(at: event.locationInWindow) }
            return event
        }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Once out, the ghost is moved from here: an event for every
                // move of the pointer, where the 60 Hz tick stepped behind it
                // on a 120 Hz display.
                if self.host.drag.attach.active {
                    self.host.drag.updateDragGhost()
                } else if self.host.drag.attach.pullsOut(to: NSEvent.mouseLocation) {
                    self.state.buddy.emote(.love)
                    self.host.drag.showDragGhost()
                }
            }
            return event
        }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            MainActor.assumeIsolated { self?.released() }
            return event
        }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            // Every click in every app ends here; only the release of a drag
            // of ours is worth a look.
            guard MainActor.assumeIsolated({ self?.host.drag.attach.active == true }) else { return }
            Task { @MainActor in self?.host.drag.dropBuddy() }
        }
    }

    private func pressed(at point: CGPoint) {
        guard host.wasInIsland else { return }
        host.lastPressAt = CACurrentMediaTime()
        // A press on the island is the user at it: an Inbox (or a docked
        // card) that opened unasked takes its keys now.
        self.s.inbox.pointerArrived()
        // A press on the island is followed from this event, not from
        // the next slow tick: the drag ghost starts under the pointer.
        host.updatePollRate(pointer: NSEvent.mouseLocation, buttonDown: true)
        host.pendingIslandClick = true
        host.pressOnRung = state.mode == .compact
            && IslandWindowController.isOnRightEar(point, panelWidth: host.window?.frame.width ?? IslandWindowController.panelSize.width, notchWidth: host.notchW)
        host.petting.pressBegan()
        guard host.isBotHit(point) else { return }
        host.drag.attach.start = NSEvent.mouseLocation
        if state.mode == .expanded { state.buddy.slap() }
    }

    private func released() {
        let clicked = host.pendingIslandClick
        host.pendingIslandClick = false
        if host.drag.attach.active {
            host.drag.dropBuddy()
        } else {
            host.drag.attach.start = nil
            // compact → home; the state machine's transition opens the island.
            if clicked, state.mode != .expanded {
                host.clickedRung = host.pressOnRung
                host.fsm.click()
                host.clickedRung = false
            }
        }
    }
}
