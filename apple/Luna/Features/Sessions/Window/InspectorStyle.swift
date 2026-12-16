import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The session inspector's pieces as the session study draws them
/// (Changes, DiffReview, PullTab, Shell, Session): the state colours as
/// ink for text on their own wash, cards, pills and buttons.
@MainActor
enum InspectorInk {
    /// Text in a state's colour, dark enough on a light page, light on a dark one.
    static let added    = dynamic(light: 0x0E7A4E, dark: 0x5BD69C)
    static let removed  = dynamic(light: 0xA8322E, dark: 0xFF9C97)
    static let question = dynamic(light: 0x0B6F7B, dark: 0x6AD9E6)
    static let working  = dynamic(light: 0x1F5E99, dark: 0x8CC6FF)
    static let approval = dynamic(light: 0x9A6A00, dark: 0xF0BE52)
    /// The card's line while it waits on you (the study's #7A5200).
    static let waitingLine = dynamic(light: 0x7A5200, dark: 0xF0BE52)
    /// A failed command's output: dark in both looks, like a terminal.
    static let terminal = Color(hex: "#17151F")
    static let terminalText = Color(hex: "#E7E5EE")
    static let terminalDim = Color(hex: "#9A97A8")
    static let terminalAlarm = Color(hex: "#FF9C97")

    static func state(_ s: BotState) -> Color { Color(hex: s.hex) }

    /// The ink for a state's text on its wash.
    static func ink(_ s: BotState) -> Color {
        switch s {
        case .finished: added
        case .error: removed
        case .question: question
        case .working, .thinking, .searching: working
        case .approval, .ratelimit: approval
        default: .secondary
        }
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func ns(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light) })
    }
}

extension View {
    /// The study's card: the window's own ground, radius 10, a hairline ring.
    func inspectorCard(padding: EdgeInsets = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// A small tag: "FIX", "Open", a tab's count.
struct InspectorPill: View {
    let text: String
    var symbol: String? = nil
    var fill: Color
    var ink: Color
    var size: CGFloat = 10
    var weight: Font.Weight = .bold
    var vertical: CGFloat = 1
    var horizontal: CGFloat = 6
    var radius: CGFloat = 5

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: size - 0.5, weight: .semibold)) }
            Text(text)
        }
        .font(.system(size: size, weight: weight))
        .foregroundStyle(ink)
        .padding(.horizontal, horizontal).padding(.vertical, vertical)
        .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .fixedSize()
    }
}

/// The study's buttons: filled accent, accent-tinted, or grey.
struct InspectorButtonStyle: ButtonStyle {
    enum Tone { case primary, tinted, grey, plain }
    var tone: Tone = .grey
    var height: CGFloat = 26
    var fullWidth = false
    var size: CGFloat = 12
    /// The text's colour, when not the tone's own.
    var ink: Color? = nil
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size, weight: tone == .primary || tone == .tinted ? .semibold : .regular))
            .foregroundStyle(ink ?? foreground)
            .padding(.horizontal, tone == .plain ? 6 : 11)
            .frame(height: height)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }

    @MainActor private var foreground: Color {
        switch tone {
        case .primary: SettingsTheme.onAccent
        case .tinted: SettingsTheme.accent
        case .grey, .plain: .primary
        }
    }

    @MainActor private var background: Color {
        switch tone {
        case .primary: SettingsTheme.accent
        case .tinted: SettingsTheme.accent.opacity(0.12)
        case .grey: Color.primary.opacity(0.05)
        case .plain: .clear
        }
    }
}

/// A key's cap beside the button it presses: "⌘↩".
struct InspectorKeycap: View {
    let keys: String
    /// On the primary button: white at 85 %, its border at 40 %.
    var onAccent = false
    /// On a button whose words are in an ink of their own (red): the cap is in it too.
    var ink: Color? = nil
    var body: some View {
        Text(keys).font(.system(size: 10.5))
            .foregroundStyle(onAccent ? AnyShapeStyle(SettingsTheme.onAccent.opacity(0.85)) : ink.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 4)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(onAccent ? SettingsTheme.onAccent.opacity(0.4) : ink?.opacity(0.4) ?? Color.primary.opacity(0.12)))
    }
}

/// A meter: a 6 pt bar on a faint track.
struct InspectorMeter: View {
    let fraction: Double
    var warn = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(warn ? Color(hex: BotState.approval.hex) : SettingsTheme.accent)
                    .frame(width: max(fraction > 0 ? 4 : 0, g.size.width * min(1, fraction)))
            }
        }
        .frame(height: 6)
    }
}

/// One of the inspector's underline tabs: its title, a count in a pill, an
/// optional dot, and the underline that slides to the tab picked.
struct InspectorTabLabel: View {
    let title: String
    var count: Int? = nil
    var dot: Color? = nil
    /// A glyph before the title: another source's tab in the Inbox.
    var symbol: String? = nil
    /// The count in a meaning's ink whether picked or not: the Inbox's Failed.
    var countInk: Color? = nil
    let on: Bool
    let underline: Namespace.ID

    var body: some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
            // One line: in a narrow inspector a long title ("Branch PR #93") truncates, never wraps.
            Text(title).lineLimit(1)
            if let count {
                Text("\(count)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(countInk ?? (on ? SettingsTheme.accent : Color.secondary))
                    .padding(.horizontal, 6).frame(height: 16)
                    .background(countInk.map { $0.opacity(0.16) } ?? (on ? SettingsTheme.accent.opacity(0.14) : Color.primary.opacity(0.06)), in: Capsule())
            }
        }
        .font(.system(size: 12, weight: on ? .semibold : .regular))
        .foregroundStyle(on ? Color.primary : Color.secondary)
        .frame(height: 36)
        .padding(.horizontal, 2)
        .overlay(alignment: .bottom) {
            if on {
                Rectangle().fill(SettingsTheme.accent).frame(height: 2)
                    .matchedGeometryEffect(id: "underline", in: underline)
            }
        }
        .contentShape(.rect)
    }
}

/// A card's row: a label, its value, and an optional button at the end.
struct InspectorFactRow<V: View, T: View>: View {
    let label: String
    @ViewBuilder let value: () -> V
    @ViewBuilder var trailing: () -> T

    var body: some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            value().frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .font(.system(size: 12))
        .frame(minHeight: 22)
        .padding(.vertical, 3)
    }
}

extension InspectorFactRow where T == EmptyView {
    init(label: String, @ViewBuilder value: @escaping () -> V) {
        self.init(label: label, value: value, trailing: { EmptyView() })
    }
}

/// A small glyph button in a card: reveal, copy.
struct InspectorIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
