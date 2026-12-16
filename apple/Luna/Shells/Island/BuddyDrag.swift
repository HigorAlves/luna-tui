import AppKit
import LunaDesign
import SwiftUI
import BuddyEngine

/// The buddy pulled out of the island: pick it up, carry it as a ghost over
/// the windows it would land on, drop it on one as the chat's context.
@MainActor
final class BuddyDrag {
    private unowned let host: IslandWindowController
    private var state: IslandState { host.state }
    private var s: IslandServices { host.services }
    /// Pulling the buddy out of the island to drop it on a window.
    var attach = AttachDrag()

    init(host: IslandWindowController) { self.host = host }

    /// The buddy let go of over a window: that window becomes the chat's
    /// context, its text read with its title. The drop is the asking.
    func dropBuddy() {
        guard attach.active else { return }
        let pointer = NSEvent.mouseLocation
        // Dropped by the poll loop before the release event arrived, the
        // press must not count as a click on the island too.
        host.pendingIslandClick = false
        hideDragGhost()
        state.stateOverride = nil
        #if !APPSTORE
        guard let (target, frame) = windowAtPoint(pointer) else { return }
        // The chip names the app at once; the title and text follow once the
        // app has answered, off the main thread.
        let named = PromptContext.window(appName: target.name, title: "", url: nil)
        state.promptContext = named
        // "this" reads this window, never the app in front (`NotchChat.readTarget`).
        state.promptTarget = PromptTarget(app: target, frame: frame)
        state.windowTextNote = nil
        self.s.sounds.play("approve")
        state.buddy.emote(.happy)
        host.open(to: .prompt)
        Task { [state] in
            let context = await WindowContextCapture.capture(target, readText: true, frame: frame)
            // Unless the user removed it, or dropped on another window meanwhile.
            if let context, state.promptContext == named { state.promptContext = context }
        }
        #endif
    }

    // MARK: - The buddy pulled out of the island

    /// A drag that starts on the buddy. It becomes a pull once the pointer
    /// has gone a few points: before that it is only a press, a slap.
    struct AttachDrag {
        /// Where the press on the buddy began.
        var start: NSPoint?
        /// The buddy is out, following the pointer as a ghost.
        private(set) var active = false
        var ghost: NSPanel?
        var ghostOrigin = NSPoint.zero
        var highlight: NSPanel?
        var highlightedPid: pid_t = 0
        var lastProbe: NSPoint?

        /// Anything of a drag on the go, even one not yet pulled out.
        var underway: Bool { active || start != nil }

        /// Ends the drag, closing the ghost and the outline with it. A bare
        /// reset dropped them still on screen, drawing, until Luna quit.
        @MainActor mutating func end() {
            ghost?.close()
            highlight?.close()
            self = AttachDrag()
        }

        /// The button is up and no release came: a press that never pulled out
        /// is forgotten, and true says a pulled-out buddy must be dropped.
        mutating func releaseMissed(buttonDown: Bool) -> Bool {
            guard !buttonDown, underway else { return false }
            if active { return true }
            start = nil
            return false
        }

        /// True once, when the pointer has moved far enough to pull the buddy out.
        mutating func pullsOut(to pointer: NSPoint) -> Bool {
            guard !active, let start, hypot(pointer.x - start.x, pointer.y - start.y) > 3 else { return false }
            active = true
            return true
        }
    }

    /// The ghost's side: the compact buddy's canvas, twice as large, so it is easy to hold.
    static let ghostSize: CGFloat = 40 / 0.6

    func showDragGhost() {
        guard attach.ghost == nil else { return }
        let side = Self.ghostSize, pointer = NSEvent.mouseLocation
        attach.ghostOrigin = NSPoint(x: pointer.x - side / 2, y: pointer.y - side / 2)
        let ghost = Self.overlayPanel(frame: NSRect(origin: attach.ghostOrigin, size: CGSize(width: side, height: side)),
                                      above: 4, content: GhostBotView(canvasSize: side).lunaEnvironment())
        attach.ghost = ghost
        state.isDraggingBot = true

        // The pop is GhostBotView's (`Motion.pop`); the panel fades in under
        // it. A panel's alpha is AppKit's to animate, so this and the
        // highlight's two fades below keep their own short eases, not a
        // `Motion` token — and a fade is what Reduce Motion leaves in place.
        Self.fade(ghost, to: 1, over: 0.18, .easeOut)
    }

    func hideDragGhost() {
        attach.end()
        state.isDraggingBot = false
    }

    /// A borderless, click-through panel over everything, `above` levels over
    /// the menu bar, on every Space: the island's ghost and highlight. It
    /// starts invisible, for a fade to bring in.
    private static func overlayPanel(frame: NSRect, above: Int, content: some View) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + above)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let hosting = NSHostingView(rootView: content.lunaEnvironment())
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.alphaValue = 0
        panel.orderFront(nil)
        return panel
    }

    private static func fade(_ panel: NSPanel, to alpha: CGFloat, over duration: TimeInterval,
                             _ curve: CAMediaTimingFunctionName, then done: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: curve)
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { done?() } })
    }

    /// Where the ghost goes for a pointer — held by its centre — or nil when it
    /// is there already. The drag's events and the tick behind them both ask,
    /// and whichever comes second has no window to move.
    nonisolated static func ghostMove(from origin: CGPoint, pointer: CGPoint, size: CGFloat) -> CGPoint? {
        let target = CGPoint(x: pointer.x - size / 2, y: pointer.y - size / 2)
        return target == origin ? nil : target
    }

    /// The ghost stays under the pointer exactly: it is held, so it does not trail.
    func updateDragGhost() {
        guard let ghost = attach.ghost,
              let origin = Self.ghostMove(from: attach.ghostOrigin, pointer: NSEvent.mouseLocation,
                                          size: Self.ghostSize) else { return }
        attach.ghostOrigin = origin
        ghost.setFrameOrigin(origin)
    }

    // MARK: - The window the buddy would land on

    /// How far the pointer travels before the attach-drag looks again for the
    /// window under it.
    nonisolated static let highlightProbeDistance: CGFloat = 8

    nonisolated static func highlightNeedsProbe(last: CGPoint?, pointer: CGPoint) -> Bool {
        guard let last else { return true }
        return hypot(pointer.x - last.x, pointer.y - last.y) >= highlightProbeDistance
    }

    /// Outlines the window under the dragged buddy in white, the window a
    /// release would attach to the chat.
    func updateWindowHighlight() {
        let pointer = NSEvent.mouseLocation
        // Finding the window under the pointer copies the window server's whole
        // list, and the answer only changes once the pointer has gone somewhere.
        guard Self.highlightNeedsProbe(last: attach.lastProbe, pointer: pointer) else { return }
        attach.lastProbe = pointer
        guard let listed = host.windows.window(at: pointer) else {
            // Over no window: the outline fades away.
            if let fading = attach.highlight {
                attach.highlight = nil
                attach.highlightedPid = 0
                Self.fade(fading, to: 0, over: 0.12, .easeIn) { fading.close() }
            }
            return
        }
        // The list's bounds are y-down; a panel of ours is placed y-up.
        let frame = DesktopSpace.current.flipped(listed.bounds)
        if listed.pid == attach.highlightedPid, let outline = attach.highlight {
            // The same window: windows rarely move under a drag, so it just follows.
            if outline.frame != frame { outline.setFrame(frame, display: false) }
            return
        }
        // Another window: the old outline goes at once, the new one fades in.
        attach.highlight?.close()
        attach.highlightedPid = listed.pid
        let outline = Self.overlayPanel(frame: frame, above: 2, content:
            RoundedRectangle(cornerRadius: 12)
                .stroke(.white.opacity(0.75), lineWidth: 3)
                .shadow(color: .white.opacity(0.5), radius: 16)
                .padding(2)
                .ignoresSafeArea())
        attach.highlight = outline
        Self.fade(outline, to: 1, over: 0.14, .easeOut)
    }

    /// The window under `point`: its app, and its listed bounds (y-down),
    /// which name it among the app's windows (`AccessibilityBridge.window(ofPID:matching:)`).
    private func windowAtPoint(_ point: NSPoint) -> (WindowContextCapture.Target, CGRect)? {
        guard let listed = host.windows.window(at: point),
              let target = WindowContextCapture.Target(NSRunningApplication(processIdentifier: listed.pid)) else { return nil }
        return (target, listed.bounds)
    }
}

// MARK: - Ghost bot view

/// The buddy in the drag ghost's panel, popping in from a third of its size.
struct GhostBotView: View {
    let canvasSize: CGFloat
    @Environment(IslandState.self) private var state
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BotCanvasView(state: state)
            .frame(width: canvasSize, height: canvasSize)
            // Under Reduce Motion it is its full size from the start, and
            // the panel's own fade is how it arrives.
            .scaleEffect(arrived ? 1 : Motion.scale(0.35, reduceMotion))
            .onAppear {
                withAnimation(Motion.pop(reduceMotion)) { arrived = true }
            }
    }
}
