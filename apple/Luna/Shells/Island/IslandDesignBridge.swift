import SwiftUI
import LunaDesign

// The app's types, handed to the design system's components as plain values.

extension NotchPriorityMark {
    init(_ priority: BoardPriority) {
        let s = priority.symbol
        self.init(symbol: s.name, value: s.value, label: priority.label,
                  isUrgent: priority == .urgent, isNone: priority == .none)
    }
}

extension NotchPriority {
    init(priority: BoardPriority) { self.init(priority: NotchPriorityMark(priority)) }
}

extension NotchTimeMark {
    static func priority(_ priority: BoardPriority) -> NotchTimeMark { .priority(NotchPriorityMark(priority)) }
}

extension NotchPriorityBadge {
    init(priority: ChatPriority) { self.init(label: priority.label, isTop: priority == .p0) }
}

extension NotchClockPill {
    init(_ text: String, tone: BoardClocks.Clock.Tone) { self.init(text, tone: Self.tone(tone)) }

    /// A clock drawn from its elapsed time and limit.
    init(elapsed: TimeInterval, limit: TimeInterval?) {
        let clock = BoardClocks.Clock(kind: .waiting, elapsed: elapsed, limit: limit)
        self.init(Self.words(elapsed: elapsed, limit: limit), tone: clock.tone)
    }

    /// "18 m of 1 h"; past the limit "over 1 h 10 m" (by how much); "52 m" with none.
    nonisolated static func words(elapsed: TimeInterval, limit: TimeInterval?) -> String {
        guard let limit else { return Inbox.span(elapsed) }
        return elapsed >= limit ? "over \(Inbox.span(elapsed - limit))" : "\(Inbox.span(elapsed)) of \(Inbox.span(limit))"
    }

    nonisolated static func tone(_ tone: BoardClocks.Clock.Tone) -> Tone {
        switch tone {
        case .plain: .plain
        case .warn: .warn
        case .over: .over
        }
    }

}

extension ChecksGlyph {
    init(checks: GitHubPullRequest.Checks) {
        let state: State = switch checks {
        case .passing: .passing
        case .failing: .failing
        case .running: .running
        case .none: .none
        }
        self.init(checks: state)
    }
}

extension NotchTab {
    init(symbol: String, label: String, isOn: Bool, accent: Color, dot: IslandTab.Dot?, count: Int? = nil,
         action: @escaping () -> Void) {
        self.init(symbol: symbol, label: label, isOn: isOn, accent: accent, dotHex: dot?.hex, count: count, action: action)
    }
}

extension BrandTile {
    init(integration: Integration, size: CGFloat = 24) {
        self.init(glyph: integration.glyphAsset, colorHex: integration.brandColorHex, size: size)
    }
}
