import Foundation

/// How much of a session's thread shows (Labs: Session tools), per session: Summary keeps your
/// prompts, the final replies and the markers, the work folded to its one line; Normal is the
/// thread as it always was; Detailed opens every tool row and every thought. ⌃⌘1–⌃⌘3 while the
/// thread, not the composer, has the keys (⌘1–⌘6 are the window's modes).
enum ThreadDetail {
    enum Level: String, CaseIterable, Hashable, Sendable {
        case summary, normal, detailed

        var label: String {
            switch self {
            case .summary: "Summary"
            case .normal: "Normal"
            case .detailed: "Detailed"
            }
        }
    }

    /// Whether a message of this role shows at this level; `isFinal`: an assistant message that is its turn's answer.
    nonisolated static func keeps(_ role: AgentMessage.Role, isFinal: Bool, _ level: Level) -> Bool {
        guard level == .summary else { return true }
        switch role {
        case .user, .marker: return true
        case .assistant: return isFinal
        case .tool, .thought: return false
        }
    }

    /// The turn's work, open or folded to its line before any click.
    nonisolated static func workOpen(_ level: Level, running: Bool) -> Bool {
        switch level {
        case .summary: false
        case .normal: running
        case .detailed: true
        }
    }

    /// Every tool row open (Detailed); nil leaves each to its click.
    nonisolated static func toolsOpen(_ level: Level) -> Bool? { level == .detailed ? true : nil }

    /// Every thought open (Detailed); nil leaves each to its click.
    nonisolated static func thoughtsOpen(_ level: Level) -> Bool? { level == .detailed ? true : nil }

    nonisolated static func level(forKey key: String, controlCommand: Bool) -> Level? {
        guard controlCommand else { return nil }
        switch key {
        case "1": return .summary
        case "2": return .normal
        case "3": return .detailed
        default: return nil
        }
    }

    /// A marker's divider: its words, then its time.
    nonisolated static func markerLine(_ marker: AgentMessage) -> String {
        [marker.text, ReplyText.time(marker.sentAt)].compactMap { $0 }.joined(separator: " · ")
    }

    nonisolated static func markerSymbol(_ kind: ThreadMarker.Kind?) -> String {
        switch kind {
        case .stopped: "stop.circle"
        case .model: "cpu"
        case .mode: "slider.horizontal.3"
        case .compacted: "arrow.down.right.and.arrow.up.left"
        case .refused: "hand.raised"
        case .note: "clock.badge.checkmark"
        case nil: "minus"
        }
    }
}
