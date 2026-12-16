import SwiftUI

// The island's small marks (docs/design/island/island-redesign.html, "Components"):
// status pills, clock pills, priority, tags and the P0 badge. The window's
// shapes and meanings, on black.

/// A state as a pill: a dot in the state's colour, its name lightened to read
/// on black, on the colour at 20 %. "Working", "Needs you", "Done".
public struct NotchStatusPill: View {
    public enum Status: Equatable, Sendable {
        case working, needsYou, done
        /// Any other state: its words and its colour.
        case other(String, hex: String)

        public var label: String {
            switch self {
            case .working: "Working"
            case .needsYou: "Needs you"
            case .done: "Done"
            case .other(let label, _): label
            }
        }

        public var hex: String {
            switch self {
            case .working: NotchInk.working
            case .needsYou: NotchInk.needsYou
            case .done: NotchInk.done
            case .other(_, let hex): hex
            }
        }
    }

    public let status: Status

    public init(status: Status) {
        self.status = status
    }

    public var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(hex: status.hex)).frame(width: 7, height: 7)
            Text(status.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(NotchInk.text(status.hex))
        }
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Color(hex: status.hex).opacity(0.2), in: .capsule)
        .fixedSize()
    }
}

/// A clock against its limit: "18 m of 1 h" quiet, amber from 80 %, red
/// "over 1 h 10 m" past it — the board's clock rules (`BoardClocks.Clock`).
public struct NotchClockPill: View {
    public let text: String
    public enum Tone: Equatable, Sendable { case plain, warn, over }
    public let tone: Tone

    public init(_ text: String, tone: Tone) {
        self.text = text; self.tone = tone
    }

    /// Its fill and ink: quiet, amber, red.
    public nonisolated static func hex(_ tone: Tone) -> String? {
        switch tone {
        case .plain: nil
        case .warn: NotchInk.needsYou
        case .over: NotchInk.alarm
        }
    }

    public var body: some View {
        let hex = Self.hex(tone)
        HStack(spacing: 3) {
            // Over says so in words; the stopwatch is for a clock still running.
            if tone != .over { Image(systemName: "stopwatch").font(.system(size: 9, weight: .semibold)) }
            Text(text).monospacedDigit()
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(hex.map(NotchInk.text) ?? NotchInk.secondary)
        .padding(.horizontal, 7).padding(.vertical, 1.5)
        .background(hex.map { Color(hex: $0).opacity(tone == .over ? 0.25 : 0.22) } ?? Color.white.opacity(0.08), in: .capsule)
        .fixedSize()
    }
}

/// A ticket priority as the island draws it: its symbol, how many bars are lit, and its name.
public struct NotchPriorityMark: Equatable, Sendable {
    public var symbol: String
    public var value: Double?
    public var label: String
    public var isUrgent = false
    public var isNone = false

    public init(symbol: String, value: Double? = nil, label: String, isUrgent: Bool = false, isNone: Bool = false) {
        self.symbol = symbol
        self.value = value
        self.label = label
        self.isUrgent = isUrgent
        self.isNone = isNone
    }
}

/// A ticket's priority on black: a dash for none, one to three bars, a red
/// square for urgent — the board's `PriorityGlyph`, in the island's inks.
public struct NotchPriority: View {
    public let priority: NotchPriorityMark

    public init(priority: NotchPriorityMark) {
        self.priority = priority
    }

    public var body: some View {
        Group {
            if priority.isUrgent {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 9, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(Color(hex: NotchInk.alarm), in: .rect(cornerRadius: 4, style: .continuous))
            } else {
                let s = (name: priority.symbol, value: priority.value)
                Image(systemName: s.name, variableValue: s.value)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(priority.isNone ? Color.white.opacity(0.4) : .white)
                    .frame(width: 14, height: 14)
            }
        }
        .help(priority.label)
        .accessibilityLabel(priority.label)
    }
}

/// A label on a ticket: its words on white at 10 %.
public struct NotchTag: View {
    public let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.8))
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(NotchInk.fill, in: .capsule)
            .fixedSize()
    }
}

/// A message's priority, "P0": white on red for P0, quieter below it.
public struct NotchPriorityBadge: View {
    public let label: String
    /// P0: white on red.
    public let isTop: Bool

    public init(label: String, isTop: Bool) {
        self.label = label
        self.isTop = isTop
    }

    public var body: some View {
        let p0 = isTop
        Text(label).font(.system(size: 10, weight: .bold))
            .foregroundStyle(p0 ? .white : NotchInk.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(p0 ? Color(hex: NotchInk.alarm) : NotchInk.fill, in: .rect(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }
}
