import SwiftUI
import LunaDesign

/// One of Luna's choices: the number that picks it, its picture, its name and
/// a word on what it does. A click picks it, as its number does; the row
/// under the pointer lights in the buddy's colour (`SnapAccent`).
struct AskOptionRow: View {
    let option: AskOption
    let accent: SnapAccent
    let lit: Bool
    let pick: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 30

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                Text("\(option.id)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: "#A0A5AC"))
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.08)))
                ArrangeThumbnail(thumbnail: option.thumbnail, accent: accent)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(option.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(option.detail).font(.system(size: 10.5)).foregroundStyle(Color(hex: "#8E949C")).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Self.height)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(accent.color.opacity(lit ? 0.16 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Motion.select(reduceMotion), value: lit)
        .accessibilityLabel("\(option.id): \(option.name)\(option.detail.isEmpty ? "" : ", \(option.detail)")")
    }
}
