import SwiftUI
import LunaDesign

/// A header tab on the island's black (docs/design/island/island-redesign.html,
/// "Components" · Header tabs). Chosen: its icon and name in the buddy's
/// colour, on a white-at-12 % plate. Others: the icon alone, 26 points wide,
/// with a state dot when something there wants you. Drop and Settings are
/// drawn with it too.
public struct NotchTab: View {
    public let symbol: String
    public let label: String
    public let isOn: Bool
    public let accent: Color
    public var dotHex: String? = nil
    /// After the chosen tab's name: "Inbox 4".
    public var count: Int? = nil
    public let action: () -> Void

    public init(symbol: String, label: String, isOn: Bool, accent: Color, dotHex: String? = nil, count: Int? = nil, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.isOn = isOn
        self.accent = accent
        self.dotHex = dotHex
        self.count = count
        self.action = action
    }
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public static let height: CGFloat = 24
    public static let iconWidth: CGFloat = 26
    public static let radius: CGFloat = 7

    /// An unchosen tab's icon: 55 % white, 75 % under the pointer.
    public nonisolated static func restingOpacity(hovered: Bool) -> Double { hovered ? 0.75 : 0.55 }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isOn ? accent : Color.white.opacity(Self.restingOpacity(hovered: isHovered)))
                if isOn {
                    HStack(spacing: 4) {
                        Text(label)
                        if let count { Text("\(count)").monospacedDigit() }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                    // The name slides out from its icon; under Reduce
                    // Motion it only fades.
                    .transition(reduceMotion ? AnyTransition.opacity
                                : AnyTransition.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .padding(.horizontal, isOn ? 9 : 0)
            .frame(minWidth: Self.iconWidth, minHeight: Self.height)
            .background(isOn ? Color.white.opacity(0.12) : isHovered ? Color.white.opacity(0.07) : Color.clear,
                        in: .rect(cornerRadius: Self.radius, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if let dotHex, !isOn {
                    Circle().fill(Color(hex: dotHex))
                        .frame(width: 5, height: 5)
                        .offset(x: -3, y: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .onHover { isHovered = $0 }
    }
}
