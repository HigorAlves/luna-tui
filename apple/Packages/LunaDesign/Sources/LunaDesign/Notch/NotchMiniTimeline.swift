import SwiftUI

/// The day as a strip, the window's Today in one line
/// (docs/design/island/island-redesign.html, "Components" · Mini timeline): an
/// event filled in its calendar's colour, a task outlined, a suggestion
/// dashed, a focus block in focus red, now as a red line. It moves when
/// something redraws it, never on a clock of its own.
public struct NotchMiniTimeline: View {
    public struct Block: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A calendar event, in its calendar's colour.
            case event(hex: String)
            /// A task's timebox.
            case task
            /// A block Plan my day suggests, not kept yet.
            case suggestion
            /// A focus block.
            case focus
        }
        public var id: String
        public let kind: Kind
        public let start: Date
        public let end: Date

        public init(id: String, kind: Kind, start: Date, end: Date) {
            self.id = id
            self.kind = kind
            self.start = start
            self.end = end
        }
    }

    public let blocks: [Block]
    /// The span drawn: the workday, say 9 to 18.
    public let from: Date
    public let to: Date
    /// Now's line; nil when now is outside the span.
    public var now: Date? = nil

    public init(blocks: [Block], from: Date, to: Date, now: Date? = nil) {
        self.blocks = blocks
        self.from = from
        self.to = to
        self.now = now
    }

    public static let height: CGFloat = 30
    public static let barHeight: CGFloat = 18

    /// Where a moment falls on the strip, 0…1.
    public nonisolated static func fraction(_ date: Date, from: Date, to: Date) -> CGFloat {
        let span = to.timeIntervalSince(from)
        guard span > 0 else { return 0 }
        return CGFloat(min(1, max(0, date.timeIntervalSince(from) / span)))
    }

    /// A block's left edge and width as fractions of the strip; nil when it
    /// falls wholly outside it.
    public nonisolated static func extent(_ b: Block, from: Date, to: Date) -> (x: CGFloat, width: CGFloat)? {
        guard b.end > from, b.start < to else { return nil }
        let x = fraction(b.start, from: from, to: to)
        return (x, max(0, fraction(b.end, from: from, to: to) - x))
    }

    public var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.05))
                    .frame(width: w, height: Self.barHeight)
                    .offset(y: (Self.height - Self.barHeight) / 2)
                ForEach(blocks) { b in
                    if let e = Self.extent(b, from: from, to: to) {
                        block(b.kind).frame(width: max(2, e.width * w), height: Self.barHeight)
                            .offset(x: e.x * w, y: (Self.height - Self.barHeight) / 2)
                    }
                }
                if let now, now >= from, now <= to {
                    Rectangle().fill(Color(hex: NotchInk.alarm)).frame(width: 2, height: Self.height)
                        .offset(x: Self.fraction(now, from: from, to: to) * w - 1)
                }
            }
        }
        .frame(height: Self.height)
    }

    @ViewBuilder private func block(_ kind: Block.Kind) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        switch kind {
        case .event(let hex): shape.fill(Color(hex: hex).opacity(0.45))
        case .task: shape.strokeBorder(Color.white.opacity(0.8), lineWidth: 1.5)
        case .suggestion: shape.strokeBorder(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5]))
        case .focus:
            shape.fill(Color(hex: NotchInk.focus).opacity(0.3))
                .overlay(shape.strokeBorder(Color(hex: NotchInk.focus).opacity(0.8), lineWidth: 1))
        }
    }
}
