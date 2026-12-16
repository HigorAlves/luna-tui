import SwiftUI
import LunaDesign

/// Which session a view is about: its colour, its name, and what it is doing.
struct AgentWho: View {
    let task: AgentTask?
    let label: String

    var body: some View {
        HStack(spacing: 7) {
            if let task {
                Circle().fill(Color(hex: task.color)).frame(width: 8, height: 8)
                Text(task.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: "#F3F7FC"))
            }
            Text(label).font(.system(size: 12)).foregroundStyle(Color(hex: IslandStyle.quietHex))
        }
    }
}

/// What a chat is about — a window or a file — as a glass chip that glows
/// once when it is attached.
struct ContextChip: View {
    let context: PromptContext
    @State private var glowing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What was read of a window ("Safari · page text · 1,240 words"), else
    /// the app and the page's host; the name for a file.
    var label: String {
        switch context {
        case let .window(app, _, url, text):
            text?.label ?? url.flatMap { URL(string: $0)?.host }.map { "\(app) · \($0)" } ?? app
        case let .file(name, _): name
        }
    }

    private static let spectrum = ["#FF6B5B", "#F7B32B", "#2DD4A7", "#38BDF8", StateInk.thinking].map { Color(hex: $0) }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(LinearGradient(colors: Self.spectrum, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 7, height: 7)
            Text(label).font(.system(size: 11.5)).foregroundStyle(Color(hex: "#F1F2F4"))
        }
        .padding(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
        // Liquid Glass (macOS 26) in place of a flat white-at-10% capsule. The
        // arrival glow stays an explicit stroke: it is a one-shot attention cue,
        // not a surface treatment.
        .glassEffect(.regular, in: .capsule)
        .overlay { Capsule().stroke(.white.opacity(glowing ? 0.75 : 0), lineWidth: 1.5) }
        .scaleEffect(glowing ? Motion.scale(1.06, reduceMotion) : 1.0)
        .onAppear {
            // Pops in, holds a moment, lets go: the second half starts when
            // the first has landed, not on a timer set beside it.
            withAnimation(Motion.pop(reduceMotion)) { glowing = true } completion: {
                withAnimation(Motion.fade(reduceMotion).delay(0.2)) { glowing = false }
            }
        }
    }
}
