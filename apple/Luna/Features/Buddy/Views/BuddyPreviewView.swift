import SwiftUI
import QuartzCore
import BuddyEngine

/// A buddy drawn live by its own engine, outside the island: the Settings
/// picker and stage, the Agents window's headers, the board's.
///
/// It draws on the engine's clock (`BuddyFrameSchedule`), as the island's
/// canvas does: a frame costs the same whatever is in it, and a buddy
/// standing still in a window that stays open all day needs none. The gaze
/// used to wander on a sine of the clock, a new picture every refresh; it
/// glances now, a new direction every few seconds that the engine eases to,
/// and follows the pointer while it is over.
struct BuddyPreviewView: View {
    let buddy: BuddyID
    var state: BotState = .idle
    var cue: StateCue = .none
    var tintBody = false
    var overrides: [String: String] = [:]
    /// Commands from outside: an emote to play, a wave. Bumping `id` replays it.
    var command: PreviewCommand? = nil

    @State private var engine: BotEngine
    @State private var frames: BuddyFrames
    @State private var side: CGFloat = 120

    init(buddy: BuddyID, state: BotState = .idle, cue: StateCue = .none, tintBody: Bool = false,
         overrides: [String: String] = [:], command: PreviewCommand? = nil) {
        self.buddy = buddy; self.state = state; self.cue = cue; self.tintBody = tintBody
        self.overrides = overrides; self.command = command
        // Set up before the first frame, so it never draws anyone else.
        let e = BotEngine()
        e.buddy = buddy; e.cue = cue; e.tintBody = tintBody; e.paletteOverrides = overrides
        e.setState(state, force: true)
        e.update(dt: 1.0 / 60)
        _engine = State(initialValue: e)
        _frames = State(initialValue: BuddyFrames(following: e))
    }

    /// Where the eyes go next and how long until then, from three unit
    /// randoms: across most of the gaze's range sideways, less up and down,
    /// two to five seconds apart.
    nonisolated static func glance(_ u1: Double, _ u2: Double, _ u3: Double) -> (x: CGFloat, y: CGFloat, wait: Double) {
        (CGFloat(u1 * 1.1 - 0.55), CGFloat(u2 * 0.5 - 0.25), 2 + u3 * 3)
    }

    /// Books the next glance on the engine's own clock: it rests until then,
    /// looks, and books the one after.
    static func scheduleGlance(on engine: BotEngine) {
        let g = glance(.random(in: 0...1), .random(in: 0...1), .random(in: 0...1))
        engine.after(g.wait, group: .glance) { e in
            e.look(x: g.x, y: g.y)
            scheduleGlance(on: e)
        }
    }

    var body: some View {
        TimelineView(BuddyFrameSchedule(demand: frames.demand, paused: false)) { timeline in
            // See BotCanvasView: frameTime is the draw clock and the per-frame
            // value that keeps SwiftUI redrawing the Canvas.
            let frameTime = CACurrentMediaTime()
            Canvas { context, size in engine.drawAll(context: context, size: size, at: frameTime) }
                .onChange(of: timeline.date) { _, _ in engine.update(dt: engine.frameDelta(at: frameTime)) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { side = $0 }
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                // The pointer has the gaze; no glance interrupts it.
                engine.cancel(.glance)
                engine.look(x: tanh((p.x - side / 2) / (side * 0.67)), y: -tanh((p.y - side / 2) / (side * 0.67)))
            case .ended:
                Self.scheduleGlance(on: engine)
            }
        }
        .onAppear { Self.scheduleGlance(on: engine) }
        .onDisappear { engine.cancel(.glance) }
        .onChange(of: buddy) { _, _ in configure() }
        .onChange(of: state) { _, s in engine.setState(s) }
        .onChange(of: cue) { _, _ in configure() }
        .onChange(of: tintBody) { _, _ in configure() }
        .onChange(of: overrides) { _, _ in configure() }
        .onChange(of: command) { _, c in
            guard let c else { return }
            switch c.kind {
            case .emote(let e): engine.triggerEmote(e, silent: true)
            case .wave: engine.wave()
            }
        }
    }

    private func configure() {
        engine.buddy = buddy
        engine.cue = cue
        engine.tintBody = tintBody
        engine.paletteOverrides = overrides
    }
}

/// Something the preview should do once.
struct PreviewCommand: Equatable {
    enum Kind: Hashable { case emote(BotEmote), wave }
    let kind: Kind
    let id = UUID()
}
