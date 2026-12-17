import Foundation

/// It has gone quiet (Labs: Session tools, GxAutomation pin 41), pure: a
/// working session with no event for `quietAfter` (a running command that
/// prints nothing counts) is quiet. Luna tells you, in its thread, the Inbox
/// and the rung; the nudge it offers is sent only from your click.
enum StallWatch {
    nonisolated static let quietAfter: TimeInterval = 8 * 60

    /// A session gone quiet, as Needs you shows it.
    struct Quiet: Equatable, Sendable {
        let session: UUID
        /// "Claude Code in Usage pane".
        var who: String
        var project: String?
        /// Its last event.
        var since: Date
        /// "Last: Run xcodebuild test, started 10:31, still running."
        var last: String?
    }

    nonisolated static func isQuiet(working: Bool, lastEvent: Date, now: Date, after: TimeInterval = quietAfter) -> Bool {
        working && now.timeIntervalSince(lastEvent) >= after
    }

    /// How long until it would be quiet, from its last event.
    nonisolated static func remaining(lastEvent: Date, now: Date, after: TimeInterval = quietAfter) -> TimeInterval {
        max(0, after - now.timeIntervalSince(lastEvent))
    }

    /// "No output for 8 minutes".
    nonisolated static func title(since lastEvent: Date, now: Date) -> String {
        let minutes = max(1, Int(now.timeIntervalSince(lastEvent) / 60))
        return "No output for \(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    /// What it last did: the last tool row, still running or when it ended.
    nonisolated static func lastLine(_ messages: [AgentMessage]) -> String? {
        guard let tool = messages.last(where: { $0.role == .tool })?.tool else { return nil }
        let label = tool.label.replacingOccurrences(of: " · ", with: " ")
        let at = tool.startedAt.map { ", started \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        return tool.finished ? "Last: \(label), finished." : "Last: \(label)\(at), still running."
    }

    /// Ask where it is: the message your click steers into the turn.
    nonisolated static let nudge = "Are you stuck? Say where you are and what you're waiting on."
}
