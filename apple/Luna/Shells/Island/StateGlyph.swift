import SwiftUI
import BuddyEngine
import LunaDesign

/// A session's state as a small glyph: a state-colour disc with a black mark,
/// or a spinner while it works. Shared by the closed island, Home and Sessions.
struct StateGlyph: View {
    let state: BotState
    var size: CGFloat = 13

    var body: some View {
        Group {
            switch state {
            case .working, .thinking, .searching:
                GlyphSpinner(color: Color(hex: BotState.working.hex))
            case .approval:
                GlyphDisc(color: BotState.approval.hex, size: size) { Text("!").font(.system(size: size * 0.64, weight: .heavy, design: .rounded)) }
            case .question:
                GlyphDisc(color: BotState.question.hex, size: size) { Text("?").font(.system(size: size * 0.64, weight: .heavy, design: .rounded)) }
            case .finished:
                GlyphDisc(color: BotState.finished.hex, size: size) { Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .black)) }
            case .error:
                GlyphDisc(color: BotState.error.hex, size: size) { Image(systemName: "xmark").font(.system(size: size * 0.5, weight: .black)) }
            case .ratelimit:
                GlyphDisc(color: BotState.ratelimit.hex, size: size) { Image(systemName: "hourglass").font(.system(size: size * 0.52, weight: .bold)) }
            default:
                Circle().fill(Color(hex: "#6E7276")).padding(size * 0.3)
            }
        }
        .frame(width: size, height: size)
    }
}

/// A state-colour disc with a black mark, like the pill badges.
struct GlyphDisc<Mark: View>: View {
    let color: String
    var pulse = false
    var size: CGFloat = 14
    @ViewBuilder var mark: Mark
    @State private var live = false

    var body: some View {
        ZStack {
            if pulse {
                // The pulse's first frame, for a snapshot; Core Animation
                // takes over once the island is on screen (`LoopLayer`).
                Circle().stroke(Color(hex: color), lineWidth: 1.5)
                    .scaleEffect(0.9).opacity(live ? 0 : 0.9)
                LoopLayer(loop: .pulse(NSColor(Color(hex: color))), live: $live).opacity(live ? 1 : 0)
            }
            Circle().fill(Color(hex: color))
            mark.foregroundStyle(.black)
        }
        .frame(width: size, height: size)
    }
}

/// A quarter arc turning on a faint track. Core Animation spins it
/// (`LoopLayer`), so neither the island's loop nor SwiftUI does any work for
/// it; the shapes here are what a snapshot shows, the arc at rest.
struct GlyphSpinner: View {
    let color: Color
    @State private var live = false

    var body: some View {
        ZStack {
            Group {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 2)
                Circle().trim(from: 0, to: 0.25).stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            .opacity(live ? 0 : 1)
            LoopLayer(loop: .spin(NSColor(color)), live: $live).opacity(live ? 1 : 0)
        }
    }
}
