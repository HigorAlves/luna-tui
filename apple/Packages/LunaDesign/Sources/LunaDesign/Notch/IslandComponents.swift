import SwiftUI
import LunaDesign

// The island's shared pieces: the card every view sits on, the chips and
// fields, and the two capsule buttons.

/// The card behind an island view: near-black, a hairline edge, and a wash of
/// colour rising from below that says the state — red for an error, green for
/// done, amber for an approval, cyan for a question, pink when dizzy.
///
/// Deliberately not glass: `glassEffect` samples the black island behind it,
/// which would mute the wash and turn a signal into a surface.
public struct CardBackground<Content: View>: View {
    public enum Wash { case red, green, pink, amber, cyan }

    public let wash: Wash?
    @ViewBuilder public let content: () -> Content

    public init(wash: Wash?, @ViewBuilder content: @escaping () -> Content) {
        self.wash = wash
        self.content = content
    }

    /// The wash's colour at its strongest, at the card's bottom centre.
    public static func tint(_ wash: Wash?) -> Color {
        guard let wash else { return .clear }
        let (hex, strength): (String, Double) = switch wash {
        case .red: (StateInk.error, 0.55)
        case .green: (StateInk.finished, 0.5)
        case .pink: (StateInk.dizzy, 0.55)
        case .amber: (StateInk.approval, 0.42)
        case .cyan: (StateInk.question, 0.38)
        }
        return Color(hex: hex).opacity(strength)
    }

    public var body: some View {
        let card = RoundedRectangle(cornerRadius: 18)
        ZStack {
            card.fill(Color(hex: "#14161A"))
            // Centred below the card, so only the top of the glow shows.
            card.fill(RadialGradient(stops: [.init(color: Self.tint(wash), location: 0), .init(color: .clear, location: 0.7)],
                                     center: UnitPoint(x: 0.5, y: 1.3), startRadius: 0, endRadius: 280))
            card.stroke(.white.opacity(0.035), lineWidth: 1)
            content()
        }
    }
}

extension CardBackground where Content == EmptyView {
    /// The card alone, for a view that lays itself out over it.
    public init(wash: Wash?) {
        self.init(wash: wash) { EmptyView() }
    }
}

// MARK: - Shared sub-components

/// One line of the email composer: a fixed-width label and its field.
public struct MailField: View {
    public let label: String
    public let placeholder: String
    @Binding public var text: String

    public init(label: String, placeholder: String, text: Binding<String>) {
        self.label = label
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(Color(hex: "#80858E")).frame(width: 44, alignment: .leading)
            TextField(placeholder, text: $text).textFieldStyle(.plain).foregroundStyle(Color(hex: "#F3F7FC"))
        }
        .font(.system(size: 12.5))
        .padding(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
        .background(.white.opacity(0.06), in: .rect(cornerRadius: 10))
    }
}

// MARK: - Buttons

/// The island's emphasised action: Allow, Send, Open.
public struct PrimaryButton: View {
    public let title: String
    public let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(title, action: action)
            .font(.system(size: 12.5, weight: .medium))
            .buttonStyle(IslandButtonStyle(kind: .primary))
    }
}

/// Every other action beside it: Deny, Cancel, Close.
public struct SecondaryButton: View {
    public let title: String
    public let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(title, action: action)
            .font(.system(size: 12.5, weight: .medium))
            .buttonStyle(IslandButtonStyle(kind: .secondary))
    }
}

/// The island's two capsule buttons, with feedback: the fill lifts under the
/// pointer and the button gives a little when pressed. As
/// `.plain` buttons they did neither, and a click on Allow looked like
/// nothing had happened until the island closed.
public struct IslandButtonStyle: ButtonStyle {
    public enum Kind { case primary, secondary }
    public let kind: Kind

    public init(kind: Kind) {
        self.kind = kind
    }

    /// How far the secondary's fill lifts under the pointer.
    public static let secondaryLift = 0.06
    public static let pressedScale: CGFloat = 0.96
    public static let inset = EdgeInsets(top: 7, leading: 13, bottom: 7, trailing: 13)

    /// The primary's fill: near-white, white under the pointer.
    public static func primaryFill(lifted: Bool) -> String { lifted ? "#FFFFFF" : "#F3F7FC" }

    public func makeBody(configuration: Configuration) -> some View {
        IslandButtonBody(kind: kind, configuration: configuration)
    }
}

/// A view, not the style itself, so it can hold the hover.
private struct IslandButtonBody: View {
    let kind: IslandButtonStyle.Kind
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lifted = hovered || configuration.isPressed
        Group {
            switch kind {
            case .primary:
                configuration.label
                    .foregroundStyle(Color(hex: "#090B0F"))
                    .padding(IslandButtonStyle.inset)
                    .background(Color(hex: IslandButtonStyle.primaryFill(lifted: lifted)), in: .capsule)
            case .secondary:
                configuration.label
                    .foregroundStyle(Color(hex: "#F1F2F4"))
                    .padding(IslandButtonStyle.inset)
                    .background(Color.white.opacity(lifted ? IslandButtonStyle.secondaryLift : 0), in: .capsule)
                    // Glass for the de-emphasised action. The primary keeps
                    // its solid near-white fill: it is the emphasis, and
                    // glass would flatten the hierarchy between the two.
                    .glassEffect(.regular, in: .capsule)
            }
        }
        .modifier(PressGive(isPressed: configuration.isPressed, scale: IslandButtonStyle.pressedScale))
        .animation(Motion.press(reduceMotion), value: hovered)
        .onHover { hovered = $0 }
    }
}

/// A press that gives a little, over `Motion.press`. Reduce Motion keeps the
/// size: the fill under the pointer is the feedback then.
public struct PressGive: ViewModifier {
    public let isPressed: Bool
    public let scale: CGFloat

    public init(isPressed: Bool, scale: CGFloat) {
        self.isPressed = isPressed
        self.scale = scale
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed ? Motion.scale(scale, reduceMotion) : 1)
            .animation(Motion.press(reduceMotion), value: isPressed)
    }
}

/// The send arrow's round, near-white button.
public struct SendButtonStyle: ButtonStyle {

    public init() {
    }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 28, height: 28)
            .background(Color(hex: "#F3F7FC"), in: .circle)
            .modifier(PressGive(isPressed: configuration.isPressed, scale: 0.94))
    }
}

// MARK: - Settings island view (Point 7)
