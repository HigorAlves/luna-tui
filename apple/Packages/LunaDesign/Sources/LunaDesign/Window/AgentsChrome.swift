import SwiftUI
import LunaDesign

/// The Agents window's chrome in the buddy's theme, the way Settings draws
/// its own: segments and sidebar rows that keep their colour whether or not
/// the window is key. Stock controls go grey the moment focus leaves.

public struct ThemedSegment<T: Hashable>: Identifiable {
    public let id: T
    public let label: String
    public var symbol: String? = nil
    /// An image from the asset catalog instead of a symbol: a harness's logo.
    public var asset: String? = nil
    /// A count after the label, in a small capsule: the band's Inbox count.
    public var badge: Int? = nil
    /// The badge filled in a meaning's colour, white on it: the Inbox's amber count.
    public var badgeFill: Color? = nil

    public init(id: T, label: String, symbol: String? = nil, asset: String? = nil, badge: Int? = nil, badgeFill: Color? = nil) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.asset = asset
        self.badge = badge
        self.badgeFill = badgeFill
    }
}

/// A row of segments on a tile; the chosen one is filled with the accent,
/// or raised as a light pill when its segments carry logos (the harness
/// switch), which the accent would swallow.
public struct ThemedSegments<T: Hashable>: View {
    public let segments: [ThemedSegment<T>]
    @Binding public var selection: T
    public var raised = false
    /// Room either side of a label.
    public var labelPadding: CGFloat = 10
    /// The label's size when not the switch's own.
    public var labelSize: CGFloat? = nil

    public init(segments: [ThemedSegment<T>], selection: Binding<T>, raised: Bool = false, labelPadding: CGFloat = 10, labelSize: CGFloat? = nil) {
        self.segments = segments
        self._selection = selection
        self.raised = raised
        self.labelPadding = labelPadding
        self.labelSize = labelSize
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// The accent fill slides from the segment that had it to the one picked.
    @Namespace private var fill

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { s in
                let on = selection == s.id
                Button { selection = s.id } label: {
                    HStack(spacing: 5) {
                        if let symbol = s.symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                        if let asset = s.asset {
                            Image(asset).resizable().scaledToFit().frame(width: 13, height: 13).accessibilityHidden(true)
                        }
                        Text(s.label)
                        if let badge = s.badge, badge > 0 {
                            if let fill = s.badgeFill {
                                Text("\(badge)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5).frame(height: 15)
                                    .background(fill, in: Capsule())
                            } else {
                                Text("\(badge)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(on && !raised ? SettingsTheme.onAccent : SettingsTheme.accent)
                                    .padding(.horizontal, 5).frame(height: 15)
                                    .background(on && !raised ? SettingsTheme.onAccent.opacity(0.25) : SettingsTheme.accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .font(.system(size: labelSize ?? (raised ? 12 : 11.5), weight: on ? .semibold : .regular))
                    .foregroundStyle(on && !raised ? SettingsTheme.onAccent : Color.primary)
                    .padding(.horizontal, labelPadding).padding(.vertical, raised ? 5 : 4)
                    .frame(maxWidth: .infinity)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(pill)
                                .shadow(color: raised ? .black.opacity(0.12) : .clear, radius: 0.5)
                                .matchedGeometryEffect(id: "fill", in: fill)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(SettingsTheme.tile, in: .rect(cornerRadius: 8, style: .continuous))
        .animation(Motion.select(reduceMotion), value: selection)
    }

    private var pill: Color {
        guard raised else { return SettingsTheme.accent }
        return colorScheme == .dark ? Color.white.opacity(0.16) : .white
    }
}

/// A sidebar row: the accent behind the chosen one, its text on the accent.
public struct ThemedSidebarRow<Content: View>: View {
    public let selected: Bool
    /// The board's rows sit a little looser than the sessions' (the study's 10 / 6).
    public var horizontal: CGFloat = 8
    public var vertical: CGFloat = 5
    public let action: () -> Void
    @ViewBuilder public let content: () -> Content

    public init(selected: Bool, horizontal: CGFloat = 8, vertical: CGFloat = 5, action: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.selected = selected
        self.horizontal = horizontal
        self.vertical = vertical
        self.action = action
        self.content = content
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, horizontal).padding(.vertical, vertical)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? SettingsTheme.accent : .clear, in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? SettingsTheme.onAccent : Color.primary)
        .animation(Motion.press(reduceMotion), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The colours a row's parts take, so the sidebars agree.
public enum SidebarRowStyle {
    @MainActor public static func subtitle(selected: Bool) -> Color { selected ? SettingsTheme.onAccent.opacity(0.78) : .secondary }
    @MainActor public static func glyph(selected: Bool) -> Color { selected ? SettingsTheme.onAccent.opacity(0.85) : .secondary }
}

/// The sidebar's ground: the theme's gradient, as the Settings sidebar wears it.
public struct SidebarGround: View {

    public init() {
    }
    public var body: some View {
        LinearGradient(colors: [SettingsTheme.sidebarTop, SettingsTheme.sidebarBottom], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}
