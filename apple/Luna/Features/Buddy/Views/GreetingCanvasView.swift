import SwiftUI
import BuddyEngine
import LunaDesign

// The greeting: the island opens out of the notch and the user's buddy says
// hello its own way — Luna rises like a moon, Miso peeks over the edge (see
// `GreetMoments`, ported from docs/design/animations/buddy-moments.html) — then it
// settles, the ring and pip appear, and it folds into the compact island.

/// When the greeting's sounds and its end come, in seconds from its start.
private enum Cue {
    static let hello: Double = 1.35
    /// The ring and the pip appear.
    static let blip = Double(GreetMoments.T.ring)
    /// The last frame: the state machine is told, and the island may fold.
    static let end = Double(GreetMoments.T.end)
    /// A fold set later than this is the pointer holding the greeting open.
    static let held = end + 0.27
}

// MARK: - Geometry (the open island's 640 × 150)

private let cardRadius: CGFloat = 20

/// The closed island's width, and where its left ear holds the buddy
/// (`botPosition`'s compact x of 40).
private var closedWidth: CGFloat { IslandConst.notchWidth + 2 * 80 }

/// The compact island's ear, where the buddy lands as the greeting folds.
@MainActor
private var earPoint: CGPoint { CGPoint(x: 320 - closedWidth / 2 + 40, y: 16) }

// MARK: - One frame

/// The greeting at `t` seconds: the card and whatever the buddy's moment puts
/// behind it, the buddy, its props in front, and the minis once it folds at `tc`.
@MainActor
func drawGreeting(_ ctx: GraphicsContext, player: MomentPlayer, t: CGFloat, tc: CGFloat) {
    player.advance(to: t)
    let m = player.moment, folding = t > tc
    var card = mSeg(t, 0.18, 0.45)
    if folding { card *= 1 - mSeg(t, tc, tc + 0.18) }
    if card > 0 {
        let c0 = GreetMoments.card, shape = BuddyKit.roundedRect(c0.minX, c0.minY, c0.width, c0.height, cardRadius)
        var c = ctx
        c.opacity *= card
        c.fill(shape, with: .color(Color(hex: "#14161A")))
        c.clip(to: shape)
        m.back?(c, t)
    }
    if folding { drawMinis(ctx, grown: mEb(mSeg(t, tc + 0.24, tc + 0.42))) }
    let p = GreetMoments.pose(m, player.buddy, t: t, tc: tc, ear: earPoint)
    player.draw(ctx, p)
    if let front = m.front {
        var f = ctx
        if folding { f.opacity *= 1 - mSeg(t, tc, tc + 0.2) }
        front(f, t, p)
    }
}

// MARK: - The minis

/// Four small buddies, in the closed island's right ear as it folds: the
/// sessions' places, waiting. Luna's disc (`BuddySkin`), drawn by `BuddyShape`.
@MainActor
private func drawMinis(_ ctx: GraphicsContext, grown: CGFloat) {
    guard grown > 0.01 else { return }
    let disc = Path { path in
        path.addLines(BuddyShape.superellipse(halfWidth: 5.3, halfHeight: 4,
                                              degree: BuddySkin.luna.degree, segments: BuddySkin.luna.segments))
        path.closeSubpath()
    }
    let centre = CGPoint(x: 320 + closedWidth / 2 - 27, y: 16)
    let places: [(dx: CGFloat, dy: CGFloat, color: String)] = [(-6, -6, "#E86A6A"), (6, -6, "#3E86E0"),
                                                                (-6, 6, "#EFAE5A"), (6, 6, "#8C73F2")]
    for place in places {
        var mini = ctx
        mini.translateBy(x: centre.x + place.dx, y: centre.y + place.dy)
        mini.scaleBy(x: grown, y: grown)
        mini.fill(disc, with: .color(Color(hex: place.color)))
    }
}

// MARK: - The view

/// The greeting in the open island, from its first frame to its fold.
struct GreetingCanvasView: View {
    var state: IslandState
    @Environment(\.playSound) private var playSound

    @State private var startDate = Date()
    /// When the greeting folds: never, until the state machine says the
    /// pointer left (`.greetingInterrupt`).
    @State private var foldsAt: Double = .infinity
    @State private var told = false
    /// The buddy's greeting, playing.
    @State private var player: MomentPlayer?
    /// The sounds and the end, on their way; cancelled if the greeting is cut short.
    @State private var cues: Task<Void, Never>?

    var body: some View {
        TimelineView(.animation) { clock in
            let t = clock.date.timeIntervalSince(startDate)
            Canvas { context, _ in
                if let player { drawGreeting(context, player: player, t: CGFloat(t), tc: CGFloat(foldsAt)) }
            }
            // The last frame tells the state machine, unless the pointer holds it.
            .onChange(of: !told && t >= Cue.end && foldsAt >= Cue.held) { _, ended in
                if ended { tell() }
            }
        }
        .onAppear(perform: begin)
        .onDisappear { cues?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .greetingHover)) { _ in
            // The pointer is on it: it stays until the pointer goes.
            if foldsAt >= Cue.held { foldsAt = .infinity }
        }
        .onReceive(NotificationCenter.default.publisher(for: .greetingInterrupt)) { _ in
            // The pointer left: it folds from where it is, and the island
            // is already closing, so nothing is left to tell.
            foldsAt = min(foldsAt, Date().timeIntervalSince(startDate))
            cues?.cancel()
        }
    }

    private func begin() {
        startDate = Date()
        foldsAt = .infinity
        told = false
        let id = state.buddySettings.buddy
        player = MomentPlayer(buddy: id, moment: GreetMoments.moment(id), settings: state.buddySettings)
        cues?.cancel()
        cues = Task {
            for (at, cue) in [(Cue.hello, "greet"), (Cue.blip, "blip")] {
                try? await Task.sleep(for: .seconds(at - Date().timeIntervalSince(startDate)))
                guard !Task.isCancelled else { return }
                playSound(cue)
            }
            // In case no frame landed on the end: a moment after it.
            try? await Task.sleep(for: .seconds(Cue.end + 0.05 - Date().timeIntervalSince(startDate)))
            if !Task.isCancelled { tell() }
        }
    }

    /// The greeting has played: the state machine may fold the island.
    private func tell() {
        guard !told else { return }
        told = true
        cues?.cancel()
        NotificationCenter.default.post(name: .greetComplete, object: nil)
    }
}
