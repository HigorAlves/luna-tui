import SwiftUI
import LunaDesign

// The summary line, the queue's pager and its stories bar
// (docs/design/island/island-redesign.html, "Components" · Summary line and queue).

/// One line that points into another tab: "**2 running** phase 3 of 5 … Sessions ›".
/// The whole line is the click.
public struct NotchSummaryLine: View {
    public let headline: String
    public var detail: String? = nil
    /// Where it goes, after the line: "Sessions".
    public var destination: String? = nil
    /// It opens Luna's window rather than a tab: "↗" in place of "›".
    public var opensWindow = false
    public let action: () -> Void

    public init(headline: String, detail: String? = nil, destination: String? = nil, opensWindow: Bool = false, action: @escaping () -> Void) {
        self.headline = headline
        self.detail = detail
        self.destination = destination
        self.opensWindow = opensWindow
        self.action = action
    }
    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(headline).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NotchInk.primary)
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.6)) }
                Spacer(minLength: 8)
                if let destination {
                    Text("\(destination) \(opensWindow ? "↗" : "›")").font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(hovered ? 0.85 : 0.6))
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.white.opacity(hovered ? 0.09 : 0.06), in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A key as the island prints it: "←", "↩", on a hairline keycap.
public struct NotchKeycap: View {
    public let key: String
    public init(_ key: String) { self.key = key }

    public var body: some View {
        Text(key).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.6))
            .padding(.horizontal, 4).frame(minHeight: 14)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
    }
}

/// Where you are in a queue: "← 1 of 4 →". The keys do the moving (through
/// `IslandWindowController.takeKeys`, in the tab that shows it); the arrows
/// are clicks too when `step` is given.
public struct NotchQueuePager: View {
    /// From 0.
    public let index: Int
    public let count: Int
    public var step: ((Int) -> Void)? = nil

    public init(index: Int, count: Int, step: ((Int) -> Void)? = nil) {
        self.index = index
        self.count = count
        self.step = step
    }

    /// "1 of 4".
    public nonisolated static func words(index: Int, count: Int) -> String {
        "\(min(index, max(count - 1, 0)) + 1) of \(count)"
    }

    public var body: some View {
        HStack(spacing: 6) {
            arrow("←", by: -1)
            Text(Self.words(index: index, count: count)).monospacedDigit()
            arrow("→", by: 1)
        }
        .font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.6))
        .fixedSize()
    }

    @ViewBuilder private func arrow(_ key: String, by delta: Int) -> some View {
        if let step {
            Button { step(delta) } label: { NotchKeycap(key) }.buttonStyle(.plain)
        } else {
            NotchKeycap(key)
        }
    }
}

/// The queue as a stories bar: one segment per item, coloured by its kind,
/// the current one bright and long, those answered green.
public struct NotchStoriesBar: View {
    public struct Segment: Equatable, Sendable {
        /// Its kind's colour: amber an approval, cyan a question, violet a plan, white a PR or a message.
        public var hex: String = "#FFFFFF"
        public var answered = false

        public init(hex: String = "#FFFFFF", answered: Bool = false) {
            self.hex = hex
            self.answered = answered
        }
    }

    public let segments: [Segment]
    /// From 0; outside the segments, none is current (Inbox zero's full bar).
    public let current: Int
    /// The Inbox's own bar: the segments share the width, as a stories bar's do.
    public var fills = false

    public init(segments: [Segment], current: Int, fills: Bool = false) {
        self.segments = segments
        self.current = current
        self.fills = fills
    }

    /// A segment's look: the current one 14 wide and full, the rest 6 wide and faint; answered ones green.
    public nonisolated static func look(_ segment: Segment, isCurrent: Bool) -> (width: CGFloat, hex: String, opacity: Double) {
        if segment.answered { return (isCurrent ? 14 : 6, NotchInk.done, 1) }
        return isCurrent ? (14, segment.hex, 1) : (6, segment.hex, 0.3)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A filling segment's look: the current one full, the rest at 35 %, those answered green at 90 %.
    public nonisolated static func fillLook(_ segment: Segment, isCurrent: Bool) -> (hex: String, opacity: Double) {
        if segment.answered { return (NotchInk.textHex(NotchInk.done), 0.9) }
        return (segment.hex, isCurrent ? 1 : 0.35)
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(segments.enumerated()), id: \.offset) { i, segment in
                if fills {
                    let look = Self.fillLook(segment, isCurrent: i == current)
                    Capsule().fill(Color(hex: look.hex).opacity(look.opacity))
                        .frame(maxWidth: .infinity).frame(height: 3)
                } else {
                    let look = Self.look(segment, isCurrent: i == current)
                    Capsule().fill(Color(hex: look.hex).opacity(look.opacity))
                        .frame(width: look.width, height: 3)
                }
            }
        }
        .animation(Motion.select(reduceMotion), value: segments)
        .animation(Motion.select(reduceMotion), value: current)
        .accessibilityLabel(NotchQueuePager.words(index: current, count: segments.count))
    }
}
