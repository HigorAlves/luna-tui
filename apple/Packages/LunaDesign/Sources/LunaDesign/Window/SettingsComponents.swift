import SwiftUI
import LunaCore
import LunaDesign
import AppKit

// MARK: - Palette

/// Colors of the settings window. The accent, the sidebar and the page are
/// the chosen buddy's theme (`LunaThemeSource`), so they change with the
/// buddy; cards, strokes and tiles stay neutral. Each adapts to dark mode.
@MainActor
public enum SettingsTheme {
    public static var accent: Color        { themed(\.accent) }
    public static var accentWash: Color    { themed(\.accent, light: 0.16, dark: 0.22) }
    /// Text on the accent: white or near-black, whichever reads.
    public static var onAccent: Color      { themed(\.onAccent) }
    public static var page: Color          { themed(\.page) }
    public static var sidebarTop: Color    { themed(\.sidebarTop) }
    public static var sidebarBottom: Color { themed(\.sidebarBottom) }
    public static let sidebarStroke = dynamic(light: (1, 1, 1, 0.7), dark: (1, 1, 1, 0.06))
    public static let selection     = dynamic(light: (0, 0, 0, 0.07), dark: (1, 1, 1, 0.09))
    public static let card          = dynamic(light: (1, 1, 1, 0.75), dark: (1, 1, 1, 0.05))
    public static let cardStroke    = dynamic(light: (0, 0, 0, 0.07), dark: (1, 1, 1, 0.08))
    public static let tile          = dynamic(light: (0, 0, 0, 0.035), dark: (1, 1, 1, 0.05))

    private typealias RGBA = (CGFloat, CGFloat, CGFloat, CGFloat)

    /// One theme token for each appearance. Reading `LunaThemeSource.current`
    /// here, inside a view's body, is what redraws the window on a new buddy.
    private static func themed(_ token: KeyPath<BuddyTheme.Tokens, String>,
                               light: CGFloat = 1, dark: CGFloat = 1) -> Color {
        let theme = LunaThemeSource.current
        let l = RGB(hex: theme.light[keyPath: token]), d = RGB(hex: theme.dark[keyPath: token])
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (c, a) = isDark ? (d, dark) : (l, light)
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: a)
        })
    }

    private static func dynamic(light: RGBA, dark: RGBA) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
    }
}

// MARK: - Sidebar icon

/// A rounded, filled square holding a white glyph, like System Settings.
public struct SettingsIconTile: View {
    public let symbol: String
    public let tint: Color
    public var size: CGFloat = 24

    public init(symbol: String, tint: Color, size: CGFloat = 24) {
        self.symbol = symbol
        self.tint = tint
        self.size = size
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// An integration's mark on a tile in its brand colour, the way its own app
/// icon looks: white on black.
public struct BrandTile: View {
    public let glyph: String
    public let colorHex: String
    public var size: CGFloat = 24

    public init(glyph: String, colorHex: String, size: CGFloat = 24) {
        self.glyph = glyph
        self.colorHex = colorHex
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        shape
            .fill(Color(hex: colorHex))
            // White and black tiles both need an edge on one of the two backgrounds.
            .overlay(shape.strokeBorder(SettingsTheme.cardStroke))
            .frame(width: size, height: size)
            .overlay {
                Image(glyph)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .padding(size * 0.22)
            }
            .accessibilityHidden(true)
    }
}

/// A logo on a quiet tile, in the brand's own drawing: black on a light
/// window and white on a dark one, or in its colours when it has them.
public struct LogoTile: View {
    public let asset: String
    public var size: CGFloat = 32

    public init(asset: String, size: CGFloat = 32) {
        self.asset = asset
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        shape
            .fill(SettingsTheme.tile)
            .overlay(shape.strokeBorder(SettingsTheme.cardStroke))
            .frame(width: size, height: size)
            .overlay {
                Image(asset)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.2)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Cards and rows

/// A rounded group of rows separated by inset hairlines.
public struct SettingsCard<Content: View>: View {
    @ViewBuilder public var content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider().padding(.horizontal, 14) }
                    row
                }
            }
        }
        .background(SettingsTheme.card, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(SettingsTheme.cardStroke))
    }
}

/// A card row: an outline glyph, a title, and a trailing control.
public struct SettingsRow<Trailing: View>: View {
    public let title: String
    public var symbol: String? = nil
    public var subtitle: String? = nil
    /// A shortcut on this row that macOS or another app has: said under it.
    public var refusal: String? = nil
    @ViewBuilder public var trailing: Trailing

    public init(title: String, symbol: String? = nil, subtitle: String? = nil, refusal: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self.refusal = refusal
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let refusal {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }
}

/// A switch row in the accent color.
public struct SettingsToggleRow: View {
    public let title: String
    public var symbol: String? = nil
    public var subtitle: String? = nil
    @Binding public var isOn: Bool

    public init(title: String, symbol: String? = nil, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self._isOn = isOn
    }

    public var body: some View {
        SettingsRow(title: title, symbol: symbol, subtitle: subtitle) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(SettingsTheme.accent)
        }
    }
}

/// A small glyph-and-label heading above a card.
public struct SettingsSectionHeader: View {
    public let title: String
    public var symbol: String? = nil

    public init(title: String, symbol: String? = nil) {
        self.title = title
        self.symbol = symbol
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12))
            }
            Text(title).font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 2)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An explanatory note under a card.
public struct SettingsFootnote: View {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "info.circle.fill")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 2)
    }
}

/// A large tappable tile for picking among a few options. The selected tile
/// gets the accent outline and a wash of it.
public struct SettingsSelectionCard<Content: View>: View {
    public let isSelected: Bool
    public var isEnabled: Bool = true
    public let action: () -> Void
    @ViewBuilder public var content: Content

    public init(isSelected: Bool, isEnabled: Bool = true, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.isSelected = isSelected
        self.isEnabled = isEnabled
        self.action = action
        self.content = content()
    }

    public var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, minHeight: 68)
                .padding(.vertical, 6)
                .background(isSelected ? SettingsTheme.accentWash : SettingsTheme.tile,
                            in: .rect(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? SettingsTheme.accent : SettingsTheme.cardStroke,
                                  lineWidth: isSelected ? 1.5 : 1))
                .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// − value +, drawn here rather than a stock `Stepper`, which goes grey the
/// moment the window is not key. Holding a button repeats it; VoiceOver
/// reads one adjustable element and swipes it up and down.
public struct SettingsStepper: View {
    /// What VoiceOver calls it: "Workday".
    public let label: String
    /// What it shows and VoiceOver reads: "6h 15m", "None".
    public let value: String
    public var emphasized = true
    public var canDecrement = true
    public var canIncrement = true
    public var width: CGFloat = 96
    public let decrement: () -> Void
    public let increment: () -> Void

    public init(label: String, value: String, emphasized: Bool = true, canDecrement: Bool = true, canIncrement: Bool = true, width: CGFloat = 96, decrement: @escaping () -> Void, increment: @escaping () -> Void) {
        self.label = label
        self.value = value
        self.emphasized = emphasized
        self.canDecrement = canDecrement
        self.canIncrement = canIncrement
        self.width = width
        self.decrement = decrement
        self.increment = increment
    }

    public var body: some View {
        HStack(spacing: 0) {
            Button(action: decrement) { Image(systemName: "minus").frame(width: 22, height: 20).contentShape(.rect) }
                .disabled(!canDecrement)
            Text(value).font(.system(size: 11.5, weight: emphasized ? .semibold : .regular))
                .monospacedDigit().lineLimit(1).frame(maxWidth: .infinity)
            Button(action: increment) { Image(systemName: "plus").frame(width: 22, height: 20).contentShape(.rect) }
                .disabled(!canIncrement)
        }
        .buttonStyle(.borderless).font(.system(size: 10))
        .buttonRepeatBehavior(.enabled)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SettingsTheme.cardStroke))
        .frame(width: width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if canIncrement { increment() }
            case .decrement: if canDecrement { decrement() }
            @unknown default: break
            }
        }
    }
}

/// A prominent button in the accent color.
public struct SettingsAccentButton: View {
    public let title: String
    public let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title).foregroundStyle(SettingsTheme.onAccent)
        }
        .buttonStyle(.borderedProminent)
        .tint(SettingsTheme.accent)
    }
}

// MARK: - Deferred content

/// Holds a view's builder and runs it when SwiftUI asks for the body.
///
/// A scene's content is built when the scene is declared, at launch, window
/// or no window: `Settings { SettingsView() }` ran `SettingsView.init` — the
/// login item's status, the Keychain cache — before the first frame, for a
/// window most launches never open.
public struct DeferredView<Content: View>: View {
    private let content: () -> Content

    public init(@ViewBuilder _ content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View { content() }
}
