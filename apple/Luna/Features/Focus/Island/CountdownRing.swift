import SwiftUI
import LunaDesign
import BuddyEngine

// MARK: - Geometry

/// The ring's maths, kept out of the view so the sweep is testable without
/// rendering — the same split `BuddyShape` and `IslandShape` already use.
enum RingGeometry {

    /// Twelve o'clock. SwiftUI's zero angle points right, so the ring is rotated
    /// a quarter turn back.
    static let startAngle = Angle.degrees(-90)

    /// Where the arc head sits for a given progress, clockwise from the top.
    /// Progress is clamped so an overrun cannot wrap the arc past full.
    static func endAngle(progress: Double) -> Angle {
        .degrees(startAngle.degrees + 360 * clamp(progress))
    }

    /// The point on the circle at `progress`, for the leading dot.
    static func head(progress: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let radians = endAngle(progress: progress).radians
        return CGPoint(x: center.x + radius * CoreGraphics.cos(radians),
                       y: center.y + radius * CoreGraphics.sin(radians))
    }

    static func clamp(_ p: Double) -> Double { min(1, max(0, p)) }
}

// MARK: - The ring

/// The hero countdown: a track, a sweeping arc in the phase accent, a glowing
/// head riding the arc, and the time in the middle.
///
/// Drawn in one `Canvas` rather than stacked `Circle().trim` shapes so the arc,
/// its glow and the head are a single pass — and so the whole thing is one
/// redraw rather than four composited layers.
struct CountdownRing: View {
    let progress: Double
    let phase: PomodoroPhase
    let display: String
    let isRunning: Bool

    var diameter: CGFloat = 92
    var lineWidth: CGFloat = 6
    /// The time's size; the Focus tab's before card draws a small ring.
    var timeSize: CGFloat = 21
    /// The phase under the time ("FOCUS"); the Focus tab's cards say it beside the ring.
    var showsLabel = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accent: Color { Color(hex: phase.accentHex) }

    var body: some View {
        ZStack {
            // The arc is animated by SwiftUI interpolating `progress` between
            // 1 Hz engine ticks, not by a TimelineView — a per-frame clock would
            // cost the idle budget for a value that moves once a second.
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = (min(size.width, size.height) - lineWidth) / 2

                // Track
                var track = Path()
                track.addArc(center: c, radius: r, startAngle: .degrees(0),
                             endAngle: .degrees(360), clockwise: false)
                ctx.stroke(track, with: .color(.white.opacity(0.07)),
                           style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

                guard progress > 0.0005 else { return }

                // Progress arc
                var arc = Path()
                arc.addArc(center: c, radius: r,
                           startAngle: RingGeometry.startAngle,
                           endAngle: RingGeometry.endAngle(progress: progress),
                           clockwise: false)
                let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round)

                // Glow first, so the crisp stroke sits on top of its own bloom.
                var glow = ctx
                glow.addFilter(.blur(radius: lineWidth * 0.9))
                glow.stroke(arc, with: .color(accent.opacity(0.55)), style: style)

                ctx.stroke(arc, with: .color(accent), style: style)

                // Head dot — the thing the eye actually tracks.
                let head = RingGeometry.head(progress: progress, center: c, radius: r)
                let dot = Path(ellipseIn: CGRect(x: head.x - lineWidth * 0.62,
                                                 y: head.y - lineWidth * 0.62,
                                                 width: lineWidth * 1.24,
                                                 height: lineWidth * 1.24))
                var dotGlow = ctx
                dotGlow.addFilter(.blur(radius: 4))
                dotGlow.fill(dot, with: .color(accent))
                ctx.fill(dot, with: .color(Color(hex: "#FFFFFF").opacity(0.92)))
            }
            // Linear over the engine's second, and not a `Motion` token: the
            // arc is a clock, joining one tick to the next.
            .animation(.linear(duration: 1), value: progress)

            VStack(spacing: 1) {
                Text(display)
                    .font(.system(size: timeSize, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: "#F3F7FC"))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(Motion.tick(reduceMotion), value: display)
                if showsLabel {
                    Text(phase.label)
                        .font(.system(size: 7, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(accent.opacity(isRunning ? 0.95 : 0.45))
                }
            }
        }
        .frame(width: diameter, height: diameter)
        // A slow breath while running, so a paused timer is obvious at a glance
        // without reading the label.
        .scaleEffect(isRunning ? 1 : 0.97)
        .opacity(isRunning ? 1 : 0.72)
        .animation(Motion.fade(reduceMotion), value: isRunning)
    }
}

// MARK: - Session pips

/// The chain: one pip per focus session in the cycle, filled as they complete.
struct SessionPips: View {
    let total: Int
    let done: Int
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(1, total), id: \.self) { i in
                Circle()
                    .fill(i < done ? accent : Color.white.opacity(0.16))
                    .frame(width: 5, height: 5)
                    .overlay(
                        Circle()
                            .stroke(accent, lineWidth: i == done ? 1 : 0)
                            .scaleEffect(1.9)
                            .opacity(i == done ? 0.55 : 0)
                    )
            }
        }
        .animation(Motion.pop(reduceMotion), value: done)
    }
}
