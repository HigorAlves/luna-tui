import SwiftUI
import LunaDesign

// The session's steps, rolling up one line at a time: the newest on the lower
// line with a shimmer, the one before it smaller and dimmer above.

/// The newest step, as the ticker follows it: its text as well as how many
/// there are. A session keeps its last 60 steps, so past that the count
/// stands still while steps keep arriving, and a ticker that followed the
/// count stopped moving.
struct TickerStep: Equatable {
    let count: Int
    let text: String

    static func newest(of task: AgentTask?) -> TickerStep? {
        guard let steps = task?.steps, let last = steps.last else { return nil }
        return TickerStep(count: steps.count, text: last)
    }
}

/// What the ticker does about the newest step it has been told of.
enum TickerMove: Equatable {
    /// Nothing: it is showing it already, there is none, or a roll is under
    /// way — which asks again when it ends.
    case stay
    /// Show it without a roll: the first step, or Reduce Motion.
    case settle
    /// Roll to it.
    case roll

    static func toward(_ newest: TickerStep?, shown: TickerStep?, rolling: Bool, reduceMotion: Bool) -> TickerMove {
        guard let newest, !rolling, newest != shown else { return .stay }
        return shown == nil || reduceMotion ? .settle : .roll
    }
}

struct TickerView: View {
    let task: AgentTask?

    /// One of the ticker's three lines, and where it is in a roll.
    struct Line: Equatable {
        var text: String
        /// From the top of the ticker: 0 is the upper line, 22 the lower, 44 out of sight below.
        var y: CGFloat
        /// 0 for the step being worked on, 1 for a finished one — smaller,
        /// dimmer, ticked and nudged left. A roll takes a line from 0 to 1.
        var done: Double
        var opacity: Double

        static let upper = Line(text: "…", y: 0, done: 1, opacity: 1)
        static let lower = Line(text: "…", y: 22, done: 0, opacity: 1)
        static let waiting = Line(text: "", y: 44, done: 0, opacity: 0)
    }

    @State private var above = Line.upper
    @State private var current = Line.lower
    /// The next step, below the ticker until a roll brings it up.
    @State private var incoming = Line.waiting

    /// The step `current` shows; nil until there is one.
    @State private var shown: TickerStep?
    /// The newest step there is. Kept as state so the end of a roll, which
    /// runs long after the body that started it, reads today's.
    @State private var latest: TickerStep?
    @State private var rolling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A finished line is drawn at 11.5 points against the current one's 13.
    static let finishedScale: CGFloat = 11.5 / 13

    /// The roll is the ticker's own gesture, not one of `Motion`'s: the
    /// prototype's ticker curve, with the old line gone a little before the
    /// other two land so the three are never all in view.
    private static let roll = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.38)
    private static let rollAway = Animation.easeOut(duration: 0.28)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            draw(above, shimmers: false)
            draw(current, shimmers: true)
            // Only a roll shows the incoming line, so only then does its shimmer run.
            draw(incoming, shimmers: rolling)
        }
        .frame(height: 44)
        .clipped()
        // Lines fade at the ticker's top and bottom edges rather than being cut.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .onAppear {
            // Set, never animated: Home is mounted as its tab arrives, and
            // that arrival must not fade the rows in from their placeholders.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                latest = TickerStep.newest(of: task)
                settle(on: latest)
            }
        }
        .onChange(of: TickerStep.newest(of: task)) { _, newest in
            latest = newest
            follow()
        }
    }

    private func draw(_ line: Line, shimmers: Bool) -> some View {
        TickerRowView(text: line.text, phase: line.done, shimmers: shimmers)
            .scaleEffect(1 - line.done * (1 - Self.finishedScale), anchor: .leading)
            .offset(x: -10 * line.done, y: line.y)
            .opacity(line.opacity)
    }

    /// Brings the ticker to the newest step. Called when one arrives and
    /// again when a roll ends: a step that arrived during a roll used to be
    /// dropped, and the one before it stayed on screen until the next.
    private func follow() {
        guard let latest else { return }
        switch TickerMove.toward(latest, shown: shown, rolling: rolling, reduceMotion: reduceMotion) {
        case .stay: break
        case .settle: if shown == nil { settle(on: latest) } else { swap(to: latest) }
        case .roll: roll(to: latest)
        }
    }

    /// Shows a step with the one before it above, without a transition.
    private func settle(on step: TickerStep?) {
        shown = step
        guard let step, let steps = task?.steps else { return }
        above.text = step.count > 1 ? steps[step.count - 2] : "…"
        current.text = step.text
    }

    /// The step shown moves up a line and the new one takes its place, with
    /// no roll: what Reduce Motion gets.
    private func swap(to step: TickerStep) {
        shown = step
        above.text = current.text
        current.text = step.text
    }

    /// The upper line leaves upwards, the lower one takes its place, and the
    /// new step rises into the lower line. When they have landed the three are
    /// put back where they started, each holding the text it now shows — on
    /// the animation's own end, not on a timer set to outlast it.
    private func roll(to step: TickerStep) {
        rolling = true
        incoming = Line(text: step.text, y: Line.waiting.y, done: 0, opacity: 0)
        withAnimation(Self.rollAway) {
            above.y = -22
            above.opacity = 0
        }
        withAnimation(Self.roll) {
            current.y = Line.upper.y
            current.done = 1
            incoming.y = Line.lower.y
            incoming.opacity = 1
        } completion: {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                shown = step
                above = Line(text: current.text, y: Line.upper.y, done: 1, opacity: 1)
                current = Line(text: incoming.text, y: Line.lower.y, done: 0, opacity: 1)
                incoming = .waiting
                rolling = false
            }
            // A step that arrived meanwhile — on the next turn, once the
            // rows have been drawn back at their start: a roll begun in
            // this one would have nowhere to animate from.
            Task { @MainActor in follow() }
        }
    }
}

/// One ticker line: a chevron and shimmering text while its step is worked
/// on, a tick and dim text once it is done, cross-fading as `phase` goes 0 → 1.
struct TickerRowView: View {
    let text: String
    let phase: Double
    /// Whether the shimmer is built at all. It runs a display-rate clock, so
    /// a row that cannot show it — completed, or off screen — goes without.
    var shimmers = true

    private static let font = Font.system(size: 13, weight: .medium)

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color(hex: IslandStyle.quietHex)).opacity(Self.clamp(1 - 2 * phase))
                Image(systemName: "checkmark").font(.system(size: 8))
                    .foregroundStyle(Color(hex: "#454850")).opacity(Self.clamp(2 * phase - 1))
            }
            .frame(width: 12)
            ZStack(alignment: .leading) {
                if shimmers {
                    TickerShimmerText(text: text)
                        .opacity(Self.clamp(1 - 1.6 * phase))
                        // It comes and goes while its row is out of sight.
                        .transition(.identity)
                }
                Text(text).font(Self.font).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(Color(hex: "#6E7276")).opacity(Self.clamp(2 * phase - 0.4))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}

/// A step's text with a highlight sweeping across it, left to right, once
/// every `Motion.Loop.shimmer` seconds.
struct TickerShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where the highlight rests when it does not sweep: four fifths of the
    /// way along, where the study's gradient sits with its animation off.
    static let restPhase: CGFloat = 0.8

    /// Where the highlight is at `time`: from a little before the text's start
    /// to a little past its end, so it enters and leaves out of sight.
    static func sweep(at time: TimeInterval) -> CGFloat {
        let lap = time.truncatingRemainder(dividingBy: Motion.Loop.shimmer) / Motion.Loop.shimmer
        return -0.1 + 1.2 * CGFloat(lap)
    }

    var body: some View {
        if reduceMotion {
            // The study stops the shimmer under `prefers-reduced-motion`,
            // and with it goes the clock that drew a frame every refresh.
            label(at: Self.restPhase)
        } else {
            TimelineView(.animation) { clock in
                label(at: Self.sweep(at: clock.date.timeIntervalSinceReferenceDate))
            }
        }
    }

    private func label(at highlight: CGFloat) -> some View {
        let dim = Color(hex: "#7c818a")
        return Text(text)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1).truncationMode(.tail)
            .foregroundStyle(LinearGradient(stops: [.init(color: dim, location: max(0, highlight - 0.3)),
                                                    .init(color: Color(hex: "#F2F3F5"), location: min(1, max(0, highlight))),
                                                    .init(color: dim, location: min(1, highlight + 0.3))],
                                            startPoint: .leading, endPoint: .trailing))
    }
}

// MARK: - Agent pills (overview right card)
