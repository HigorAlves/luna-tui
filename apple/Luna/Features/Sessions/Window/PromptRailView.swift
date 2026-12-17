import SwiftUI
import LunaDesign
import BuddyEngine

/// The prompt rail (Labs: Session tools), as the thread study draws it: a thin column at the
/// thread's right edge, a dash per prompt where it falls; the one in view in the accent, those
/// find matched in its yellow. Hovering shows the prompt's number, time and first line; a click goes there.
struct PromptRailView: View {
    let dashes: [PromptRail.Dash]
    let current: UUID?
    let preview: (PromptRail.Dash) -> PromptRail.Preview?
    let onPick: (UUID) -> Void
    @State private var hovered: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                ForEach(dashes, id: \.id) { dash in
                    let y = dash.fraction * max(0, geo.size.height - 4)
                    Capsule()
                        .fill(fill(dash))
                        .frame(width: dash.hit && dash.id != current ? 6 : 10, height: 3)
                        .frame(width: 14, height: 9)
                        .contentShape(.rect)
                        .onHover { hovered = $0 ? dash.id : (hovered == dash.id ? nil : hovered) }
                        .onTapGesture { onPick(dash.id) }
                        .offset(y: y - 3)
                        .accessibilityLabel(MessageNumbers.label(dash.number))
                        .accessibilityAddTraits(.isButton)
                }
                if let id = hovered, let dash = dashes.first(where: { $0.id == id }), let p = preview(dash) {
                    card(p)
                        .offset(x: -22, y: max(0, dash.fraction * geo.size.height - 12))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .frame(width: 14)
        .animation(Motion.fade(reduceMotion), value: hovered)
    }

    private func fill(_ dash: PromptRail.Dash) -> Color {
        if dash.id == current { return SettingsTheme.accent }
        if dash.hit { return FindHighlight.solid }
        return Color.primary.opacity(0.25)
    }

    private func card(_ p: PromptRail.Preview) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(p.label).font(.system(size: 11, design: .monospaced))
                if let time = p.time { Text("· " + time) }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            Text(p.line).font(.system(size: 11.5)).lineLimit(2)
            Text("⌥↑ ⌥↓ step between your prompts").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: 230, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }
}

/// "2 new below": read further up while the agent went on; a click goes to the end and follows it again.
struct NewBelowPill: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("\(count) new below", systemImage: "arrow.down")
                .font(.system(size: 12))
                .padding(.horizontal, 12).frame(height: 30)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Go to the end and follow the session again")
    }
}

/// An open question out of view (Labs: Session tools): a click brings its card in and flashes it.
struct OpenQuestionPill: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(text, systemImage: "arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StatusPill.shade(BotState.question.hex))
                .padding(.horizontal, 12).frame(height: 30)
                .background(Color(hex: BotState.question.hex).opacity(0.16), in: Capsule())
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Go to the question waiting on you")
    }
}
