import SwiftUI
import LunaDesign

/// A line led by its time, then a mark, its words and its one action
/// (docs/design/island/island-redesign.html, "Today" and "Home" · Up next; Tana's
/// and Rox's rows): "11:30 ▍ Standup in 12 m · 30 m  Join". Today's Next up,
/// Then and Tomorrow draw it, and Home's Up next.
public struct NotchTimeRow<Action: View>: View {
    public typealias Mark = NotchTimeMark

    public let time: String
    public var timeWidth: CGFloat = 40
    public var mark: Mark = .none
    public let title: String
    public var detail: String? = nil
    public let action: () -> Action

    public init(time: String, timeWidth: CGFloat = 40, mark: Mark = .none, title: String, detail: String? = nil,
         @ViewBuilder action: @escaping () -> Action) {
        self.time = time; self.timeWidth = timeWidth; self.mark = mark; self.title = title; self.detail = detail; self.action = action
    }

    public static var height: CGFloat { NotchRowMetrics.height }

    public var body: some View {
        HStack(spacing: 8) {
            Text(time)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(hex: Self.timeHex))
                .lineLimit(1)
                .frame(minWidth: timeWidth, alignment: .leading)
                .fixedSize()
            markView
            Text("\(Text(title).fontWeight(.semibold).foregroundStyle(NotchInk.primary))\(Text(detail.map { "  " + $0 } ?? "").foregroundStyle(NotchInk.tertiary))")
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
    }

    public nonisolated static var timeHex: String { NotchRowMetrics.timeHex }

    @ViewBuilder private var markView: some View {
        let bar = RoundedRectangle(cornerRadius: 2, style: .continuous)
        switch mark {
        case .none: EmptyView()
        case .event(let hex): bar.fill(Color(hex: hex ?? NotchInk.calendar)).frame(width: 3, height: 14)
        case .task: bar.strokeBorder(NotchInk.theme, lineWidth: 1.5).frame(width: 3, height: 14)
        case .now: bar.strokeBorder(Color(hex: NotchInk.working), lineWidth: 1.5).frame(width: 3, height: 14)
        case .priority(let p): NotchPriority(priority: p).frame(width: 14, height: 14)
        case .dot(let hex): Circle().fill(Color(hex: hex)).frame(width: 8, height: 8)
        case .meter(let p):
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Color(hex: IslandStyle.meterHex(p))).frame(width: 30 * CGFloat(min(max(p, 0), 100)) / 100)
            }
            .frame(width: 30, height: 4)
        case .symbol(let name, let hex):
            Image(systemName: name).font(.system(size: 11)).foregroundStyle(Color(hex: hex ?? IslandStyle.quietHex)).frame(width: 14)
        case .asset(let name, let hex):
            Image(name).resizable().scaledToFit().frame(width: 12, height: 12).foregroundStyle(Color(hex: hex ?? IslandStyle.quietHex))
        }
    }
}

extension NotchTimeRow where Action == EmptyView {
    public init(time: String, timeWidth: CGFloat = 40, mark: Mark = .none, title: String, detail: String? = nil) {
        self.init(time: time, timeWidth: timeWidth, mark: mark, title: title, detail: detail, action: { EmptyView() })
    }
}

/// The mark between a row's time and its words: an event filled in its
/// calendar's colour, a task outlined in the buddy's, the block under way
/// outlined in working blue; Home's a ticket's priority, a state's dot, the
/// plan limit's meter, or a line's own glyph; or none.
public enum NotchTimeMark: Equatable, Sendable {
    case none
    case event(hex: String?)
    case task
    case now
    case priority(NotchPriorityMark)
    /// A dot in a meaning's colour: green ready, red focus, amber waiting.
    case dot(hex: String)
    /// A small meter on the island's one scale.
    case meter(percent: Int)
    /// An SF Symbol, in a meaning's colour or the quiet grey.
    case symbol(String, hex: String?)
    /// An integration's glyph from the asset catalogue.
    case asset(String, hex: String?)
}

/// A time-led row's measures: 24 points tall, its time in the boards' grey.
public enum NotchRowMetrics {
    public static let height: CGFloat = 24
    public static let timeHex = "#7E838A"
}

/// A row's one action, the boards' small capsule: quiet white at 10 %, the
/// buddy's colour for what is yours to say yes to (Approve, Start, Shut down
/// the day), calendar blue for Join, amber for an agent's Allow. `large` is
/// the headline's Join.
public struct NotchRowButton: View {
    public enum Tone: Equatable, Sendable {
        case quiet
        /// The buddy's colour: Approve, Start, Shut down the day.
        case theme
        /// Blue means calendar: Join.
        case calendar
        /// Amber, for what an agent waits on: a session's Allow.
        case needsYou
    }

    public let title: String
    public var tone: Tone = .quiet
    public var large = false
    /// Adds "↗": the click opens Luna's window, or another app, on the item.
    public var opensWindow = false
    public let action: () -> Void

    public init(_ title: String, tone: Tone = .quiet, large: Bool = false, opensWindow: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.tone = tone; self.large = large; self.opensWindow = opensWindow; self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(opensWindow ? "\(title) ↗" : title)
                .font(.system(size: large ? 11.5 : 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .buttonStyle(NotchRowButtonStyle(tone: tone, large: large))
        .fixedSize()
        .accessibilityLabel(opensWindow ? "\(title), opens the window" : title)
    }

    /// Its fill and ink, by tone.
    @MainActor public static func colors(_ tone: Tone, lifted: Bool) -> (fill: Color, ink: Color) {
        switch tone {
        case .quiet: (Color.white.opacity(lifted ? 0.16 : 0.10), NotchInk.primary)
        case .theme: (lifted ? NotchInk.theme.lighter(by: 0.06) : NotchInk.theme, NotchInk.onTheme)
        case .calendar: (Color(hex: NotchInk.calendar).opacity(lifted ? 0.88 : 1), .white)
        case .needsYou: (Color(hex: NotchInk.needsYou).opacity(lifted ? 0.88 : 1), .black)
        }
    }
}

private struct NotchRowButtonStyle: ButtonStyle {
    let tone: NotchRowButton.Tone
    let large: Bool

    func makeBody(configuration: Configuration) -> some View {
        NotchRowButtonBody(tone: tone, large: large, configuration: configuration)
    }
}

/// The island's feedback, as `NotchButton` gives it: the fill lifts under
/// the pointer, the capsule gives a little when pressed.
private struct NotchRowButtonBody: View {
    let tone: NotchRowButton.Tone
    let large: Bool
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let (fill, ink) = NotchRowButton.colors(tone, lifted: hovered || configuration.isPressed)
        configuration.label
            .foregroundStyle(ink)
            .padding(.horizontal, large ? 14 : 9)
            .padding(.vertical, large ? 3 : 2)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
            .modifier(PressGive(isPressed: configuration.isPressed, scale: IslandButtonStyle.pressedScale))
            .animation(Motion.press(reduceMotion), value: hovered)
            .onHover { hovered = $0 }
    }
}
