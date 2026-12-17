import SwiftUI
import BuddyEngine

/// The island's buddy: a canvas the engine draws into, on the clock the engine
/// asks for (`BuddyFrameSchedule`), with the ring's spin in Core Animation
/// behind it. Every canvas of the main buddy shares `IslandState.buddy`'s engine.
struct BotCanvasView: View {
    var state: IslandState
    /// Room above the body for hearts and stars to rise into.
    var particleOverhang: CGFloat = 0

    // The main bot's engine lives in BuddyController, so callers can command
    // The buddy without a mounted view. The upload/normal branches and the drag
    // ghost are mutually exclusive, so they correctly share one engine.
    private var engine: BotEngine { state.buddy.engine }

    /// The ring's arc turns in Core Animation, behind the canvas (`RingLoopView`).
    @State private var ring = RingLoopHost()

    var body: some View {
        // The engine says how often its picture changes, and the timeline
        // asks for no more: a frame costs the same whatever is in it, and a
        // buddy at rest between blinks needs none.
        TimelineView(BuddyFrameSchedule(demand: state.buddy.frames.demand, paused: state.mode == .hidden)) { timeline in
            // The renderer only draws; the simulation advances in onChange
            // below, so drawing stays a pure function of (engine state,
            // frameTime) rather than mutating the engine as a side effect of
            // rendering.
            //
            // frameTime is load-bearing beyond being the draw clock: engine
            // state is a class SwiftUI cannot observe, so without a value that
            // changes every tick the Canvas compares equal frame after frame,
            // SwiftUI skips the redraw, and the picture freezes while the
            // simulation keeps running. Do not inline it into the closure body.
            let frameTime = CACurrentMediaTime()
            Canvas { context, size in engine.drawAll(context: context, size: size, at: frameTime) }
            .onChange(of: timeline.date) { _, _ in
                advance(at: frameTime)
            }
        }
        .background(RingLoopView(host: ring))
        .background(BuddyInputs(state: state, feed: feed))
        .onChange(of: state.effectiveState) { _, shown in engine.setState(shown) }
        .onChange(of: state.view) { _, _ in islandChanged() }
        .onChange(of: state.mode) { _, _ in islandChanged() }
        .onAppear {
            // A canvas can appear while the engine rests, with no tick due to
            // hand it this canvas's overhang — and the buddy would sit 20 pt
            // too high until its next blink.
            feed()
            // The island's spring resizes the canvas frame by frame without a
            // step, and an engine at rest takes none of its own: the ring's
            // layer would keep the old size and a pip its still dots. Heard
            // from AppKit's layout, so the wake waits for the turn to end.
            ring.onResize = { [engine] in DispatchQueue.main.async { engine.wake() } }
            engine.setState(state.effectiveState, force: true)
        }
    }

    /// The island opened, closed or changed view: the buddy is about to be
    /// drawn at another size. On the drop zone it becomes a mailbox; anywhere
    /// but the drop's own views it is itself again — at once if the island closed.
    private func islandChanged() {
        engine.wake()
        let view = state.view
        if state.mode != .expanded {
            state.buddy.resetMorph()
        } else if view == .upload {
            state.buddy.morph(to: 1)
        } else if view != .uploading, engine.morph > 0.01 {
            state.buddy.morph(to: 0)
        }
    }

    /// One simulation step: feed the engine its inputs, then advance it. The
    /// ring the engine leaves out of its picture is handed to its layer here,
    /// after the step and before the draw of the same frame.
    private func advance(at frameTime: Double) {
        let dt = engine.frameDelta(at: CACurrentMediaTime())
        feed()
        engine.update(dt: dt)
        if let layer = ring.view {
            layer.show(engine.ringLoop(size: layer.bounds.size, at: frameTime), at: frameTime, since: engine.t0)
        }
    }

    /// Everything the engine reads from outside. An input that changed wakes
    /// a resting engine; one that did not costs a comparison.
    private func feed() {
        engine.ringLoopsOutside = ring.isLive
        let eyes = gaze()
        engine.look(x: eyes.x, y: eyes.y)
        engine.particleOverhang = particleOverhang

        // Mostly a mailbox, its slot opens a fifth of the body while a file is
        // over it. Back to a body, the slot is shut outright, so no spring
        // carries it open into the next mailbox.
        let mailbox = engine.morph > 0.3
        engine.slotHTarget = mailbox && state.fileDragOver ? 0.20 : 0
        if engine.morph < 0.05 {
            engine.slotH = 0
            engine.slotHVel = 0
        }

        // The buddy the user picked, and how it shows state.
        let chosen = state.buddySettings
        engine.buddy = chosen.buddy
        engine.cue = chosen.stateCue
        engine.tintBody = chosen.tintBody
        engine.paletteOverrides = chosen.palettes[chosen.buddy] ?? [:]
    }

    /// Where the buddy looks, each axis −1…1: toward the pointer, from where
    /// the island has put it, eased so it turns quickly near and slowly far.
    private func gaze() -> CGPoint {
        let (width, height) = islandSize(mode: state.mode, view: state.view, progress: state.uploadProgress,
                                         nw: state.notchWidth, nh: state.notchHeight)
        let (x, y, _, _) = botPosition(mode: state.mode, view: state.view, islandW: width, islandH: height,
                                       uploadProgress: state.uploadProgress)
        // The pointer is kept in the island's screen's own space, from its
        // top-left, and the island hangs from that screen's top centre.
        let buddy = CGPoint(x: IslandGeometry.screen.frame.width / 2 - width / 2 + x, y: y)
        let pointer = state.mousePosition
        return CGPoint(x: tanh((pointer.x - buddy.x) / 260), y: -tanh((pointer.y - buddy.y) / 200))
    }
}


/// Hands a resting engine the inputs its ticks would have read: nothing
/// ticks while it rests, so a pointer that moves or a file dragged over has to
/// reach it some other way. A view of its own, so the pointer moving
/// re-evaluates this and not the canvas.
private struct BuddyInputs: View {
    var state: IslandState
    let feed: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: state.mousePosition) { _, _ in feed() }
            .onChange(of: state.fileDragOver) { _, _ in feed() }
            .onChange(of: state.buddySettings) { _, _ in feed() }
    }
}
