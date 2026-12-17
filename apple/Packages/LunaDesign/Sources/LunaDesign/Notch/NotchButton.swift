import SwiftUI
import LunaDesign

/// A capsule button on the island's black (docs/design/island/island-redesign.html,
/// "Components" · Buttons): the primary in the buddy's theme colour with its
/// key after the title ("Approve ↩"), the secondary on white at 10 %, the
/// destructive as plain red text ("Stop"). `opensWindow` adds "↗": the click
/// opens Luna's window on the item rather than acting in the notch.
/// `tinted` fills a state colour for a button that is that state's own
/// (Focus's red Start focus, the break's green): its meaning, not the theme.
public struct NotchButton: View {
    public enum Kind: Equatable, Sendable {
        case primary, secondary, destructive
        /// A state colour's fill, with near-black ink when `darkInk`, else white.
        case tinted(String, darkInk: Bool)
    }

    public let title: String
    public var kind: Kind = .secondary
    /// The key that does the same, shown after the title: "↩", "⌫", "⇥".
    public var key: String? = nil
    public var opensWindow = false
    public let action: () -> Void

    public init(_ title: String, kind: Kind = .secondary, key: String? = nil, opensWindow: Bool = false,
         action: @escaping () -> Void) {
        self.title = title; self.kind = kind; self.key = key; self.opensWindow = opensWindow; self.action = action
    }

    public static let height: CGFloat = 26

    /// The SF Symbol a key is drawn as. The characters hang high in the font
    /// ("↩" from cap height to the x-height, so it sat above the title); the
    /// symbols are centred on the capitals. A key with none stays a word ("space").
    public nonisolated static func symbol(forKey key: String) -> String? {
        ["↩": "return", "⌫": "delete.left", "⇥": "arrow.right.to.line"][key]
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(opensWindow ? "\(title) ↗" : title)
                if let key {
                    Group {
                        if let symbol = Self.symbol(forKey: key) {
                            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                        } else {
                            Text(key)
                        }
                    }
                    .opacity(kind == .secondary || kind == .destructive ? 0.5 : 0.6)
                    .accessibilityHidden(true)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
        }
        .buttonStyle(NotchButtonStyle(kind: kind))
        .fixedSize()
        .accessibilityLabel(opensWindow ? "\(title), opens the window" : title)
    }
}

/// The capsule's look, with the island's feedback: the fill lifts under the
/// pointer, the button gives a little when pressed (`PressGive`).
public struct NotchButtonStyle: ButtonStyle {
    public let kind: NotchButton.Kind

    public init(kind: NotchButton.Kind) {
        self.kind = kind
    }

    public func makeBody(configuration: Configuration) -> some View {
        NotchButtonBody(kind: kind, configuration: configuration)
    }
}

private struct NotchButtonBody: View {
    let kind: NotchButton.Kind
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lifted = hovered || configuration.isPressed
        let (fill, ink): (Color, Color) = switch kind {
        case .primary: (lifted ? NotchInk.theme.lighter(by: 0.06) : NotchInk.theme, NotchInk.onTheme)
        case .secondary: (Color.white.opacity(lifted ? 0.16 : 0.10), NotchInk.primary)
        case .destructive: (Color.white.opacity(lifted ? 0.06 : 0), NotchInk.text(NotchInk.alarm))
        case .tinted(let hex, let darkInk):
            (lifted ? Color(hex: hex).lighter(by: 0.06) : Color(hex: hex), darkInk ? NotchInk.onTheme : NotchInk.primary)
        }
        configuration.label
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(height: NotchButton.height)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
            .modifier(PressGive(isPressed: configuration.isPressed, scale: IslandButtonStyle.pressedScale))
            .animation(Motion.press(reduceMotion), value: hovered)
            .onHover { hovered = $0 }
    }
}
