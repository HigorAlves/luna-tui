import AppKit

/// The snapping hand-offs the island makes: the window server's probe, the
/// notch's rect, the global mouse monitors (only while snapping is on), the
/// keyboard palette's keys, Fill the rest and the parked shelf.
///
/// The session is driven by the global monitors and the poll loop, never by
/// SwiftUI. While another app's window is being dragged that app owns the
/// mouse and the panel is `ignoresMouseEvents`, so a gesture would never fire.
@MainActor
final class IslandSnapWiring {
    private unowned let host: IslandWindowController
    private var state: IslandState { host.state }
    private var s: IslandServices { host.services }
    private var snapMonitors: [Any] = []
    /// The keyboard palette's hold on the keys, while it has them.
    private var paletteKeys: Int?

    init(host: IslandWindowController) { self.host = host }

    /// Hands SnapService the three things only the island knows (what window
    /// is under a point, where the notch is, when to open the island), the
    /// global monitors, the palette's keys, Fill the rest and the shelf.
    func wire() {
        self.s.snap.attach(
            // Both hand over the window server's own bounds, y-down — not the
            // y-up ones the highlight flips them into (`WindowLookup.probe`).
            probe: host.windows.probe,
            track: host.windows.track,
            notchRect: { [weak self] in
                guard let self, let panel = self.host.window as? IslandPanel else { return .zero }
                let local = panel.currentIslandFrame(nw: self.host.notchW, nh: self.host.notchH)
                return CGRect(x: panel.frame.minX + local.minX, y: panel.frame.minY + local.minY,
                              width: local.width, height: local.height)
            },
            onPresentingChange: { [weak self] presenting in
                guard let self else { return }
                if presenting {
                    self.host.expand(to: .snapping)
                } else if self.state.view == .snapping, !self.s.snap.holdsIsland {
                    // The permission notice, shown over a drag, stays once the
                    // window is let go: it is what the user acts on next.
                    self.host.collapse()
                }
            }
        )

        // Global, not local: during a window drag the dragged app is key, so a
        // local monitor never sees these. Installed only while snapping is on:
        // each is a callback, and the first a copy of the window server's
        // list, for every click in every app.
        host.observe { [weak self] in
            guard let self else { return }
            guard self.s.snap.isEnabled else {
                self.snapMonitors.forEach { NSEvent.removeMonitor($0) }
                self.snapMonitors = []
                // A drag caught half-way has no release coming.
                self.s.snap.session?.cancel()
                self.s.snap.pollPresentation()
                return
            }
            guard self.snapMonitors.isEmpty else { return }
            let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
                MainActor.assumeIsolated {
                    guard self.s.snap.isEnabled else { return }
                    self.s.snap.session?.mouseDown(at: NSEvent.mouseLocation)
                }
            }
            let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
                MainActor.assumeIsolated {
                    guard self.s.snap.isEnabled else { return }
                    self.s.snap.session?.mouseUp(at: NSEvent.mouseLocation)
                    self.s.snap.pollPresentation()
                }
            }
            // Luna's own window dragged to the notch: its clicks are Luna's,
            // and only a local monitor hears them. Passed on untouched.
            let ownDown = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                MainActor.assumeIsolated {
                    if self.s.snap.isEnabled, event.window.map(IslandWindowController.isOwnSnappable) ?? false {
                        self.s.snap.session?.mouseDown(at: NSEvent.mouseLocation)
                    }
                }
                return event
            }
            let ownUp = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                MainActor.assumeIsolated {
                    if self.s.snap.isEnabled, event.window.map(IslandWindowController.isOwnSnappable) ?? false {
                        self.s.snap.session?.mouseUp(at: NSEvent.mouseLocation)
                        self.s.snap.pollPresentation()
                    }
                }
                return event
            }
            self.snapMonitors = [down, up, ownDown, ownUp].compactMap { $0 }
        }

        // ⌃⌥S: the palette opens in the island, which takes the keys; it
        // gives them back when the palette closes.
        self.s.snap.onKeyboardPaletteChange = { [weak self] open in
            guard let self else { return }
            if open {
                self.host.open(to: .snapping)
                self.paletteKeys = self.host.takeKeys({ code, modifiers in self.s.snap.handleKey(code, modifiers) },
                                                 lost: { self.s.snap.closePalette() })
            } else {
                if let keys = self.paletteKeys { self.host.releaseKeys(keys) }
                self.paletteKeys = nil
                if self.state.view == .snapping, self.state.mode == .expanded { self.host.collapse() }
            }
        }
        // Fill the rest, after a snap that leaves space: it opens on its own
        // view and takes 1–4 and esc the same way, and folds the island only
        // if nothing else has taken it since.
        self.s.snap.attachFill(island: FillController.Island(
            open: { [weak self] in self?.host.open(to: .snapFill) },
            close: { [weak self] in
                guard let self, self.state.view == .snapFill, self.state.mode == .expanded else { return }
                self.host.collapse()
            },
            takeKeys: { [weak self] handle, lost in self?.host.takeKeys(handle, lost: lost) ?? 0 },
            releaseKeys: { [weak self] owner in self?.host.releaseKeys(owner) },
            mayOffer: { [weak self] in
                guard let state = self?.state else { return false }
                return FillController.mayOffer(view: state.view, open: state.mode == .expanded,
                                               approvalPending: state.pendingApproval != nil,
                                               questionPending: state.pendingQuestion != nil)
            }))
        // The parked shelf: the closed island's rung opens it, and it takes
        // the keys the same way while open, folding the island once it is
        // empty or let go of.
        self.s.snap.attachShelf(island: ParkedShelf.Island(
            close: { [weak self] in
                guard let self, self.state.view == .parked, self.state.mode == .expanded else { return }
                self.host.collapse()
            },
            takeKeys: { [weak self] handle, lost in self?.host.takeKeys(handle, lost: lost) ?? 0 },
            releaseKeys: { [weak self] owner in self?.host.releaseKeys(owner) }))
    }

    /// The last of the snapping wiring, after the decks: another view taking the
    /// island closes the palette, and its footprint follows it.
    func wireTail() {
        // Another view taking the island, or the island closing, closes the
        // keyboard palette: its keys go back.
        host.observe { [weak self] in
            guard let self else { return }
            self.s.snap.islandShows(self.state.view, open: self.state.mode == .expanded)
        }
        // Where the window would land, on the screen, while a palette is open.
        // The panel exists only while there is a footprint to show.
        host.observe {
            self.s.footprint.show(self.s.snap.palette.footprint)
        }
    }
}
