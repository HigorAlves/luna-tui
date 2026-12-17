import Foundation

/// A coordinator and its threads (Labs: Session tools, GxCoordinator pin
/// 39), pure: a thread's report to its coordinator, the message reports go
/// in, read back as cards, and the threads whose held approval or question
/// the coordinator's chat relays. A relayed card is the thread's own,
/// answered through `HookServer.decide` / `answerQuestion`: the
/// coordinator never answers for you.
enum ThreadReports {
    /// What a thread said at a turn's end, or through `thread_report`.
    struct Report: Equatable, Sendable {
        let thread: UUID
        let name: String
        let text: String
        let at: Date
    }

    /// A report as read back from its message: what the card draws.
    struct Parsed: Equatable, Sendable {
        let name: String
        let time: String
        let text: String
    }

    nonisolated static let prefix = "Thread report · "
    /// A report is cut to this many characters: the coordinator can `thread_read` the rest.
    nonisolated static let limit = 4000

    /// The thread's last reply in the turn that just ended: the last of the
    /// agent's messages after the last of yours; nil when it said nothing.
    nonisolated static func finalReply(_ messages: [AgentMessage]) -> String? {
        for m in messages.reversed() {
            if m.role == .user && m.waiting == nil { return nil }
            if m.role == .assistant {
                let text = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    /// The report at a turn's end: none when the thread said nothing, or
    /// already reported this turn through `thread_report`.
    nonisolated static func atTurnEnd(thread: UUID, name: String, messages: [AgentMessage], reportedThisTurn: Bool, at: Date) -> Report? {
        guard !reportedThisTurn, let reply = finalReply(messages) else { return nil }
        return Report(thread: thread, name: name, text: reply, at: at)
    }

    /// "10:41": the time on the report's line.
    nonisolated static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// The one message reports go to the coordinator in: each its line, then its words.
    nonisolated static func message(_ reports: [Report]) -> String {
        reports.map { r in
            let name = r.name.replacingOccurrences(of: "\n", with: " ")
            let text = r.text.count > limit ? String(r.text.prefix(limit)) + "…" : r.text
            return "\(prefix)\(name) · \(time(r.at))\n\(text)"
        }.joined(separator: "\n\n")
    }

    /// A message read back as reports; empty for anything else.
    nonisolated static func parse(_ text: String) -> [Parsed] {
        guard text.hasPrefix(prefix) else { return [] }
        var out: [Parsed] = []
        var head: (name: String, time: String)?
        var body: [Substring] = []
        func close() {
            guard let head else { return }
            var lines = body
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            out.append(Parsed(name: head.name, time: head.time, text: lines.joined(separator: "\n")))
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(prefix) {
                close()
                let rest = line.dropFirst(prefix.count)
                if let dot = rest.range(of: " · ", options: .backwards) {
                    head = (String(rest[..<dot.lowerBound]), String(rest[dot.upperBound...]))
                } else {
                    head = (String(rest), "")
                }
                body = []
            } else {
                body.append(line)
            }
        }
        close()
        return out
    }

    /// What goes to the coordinator now: nothing while it works (the
    /// reports wait and arrive as its next message), else them all as one.
    nonisolated static func deliver(_ pending: [Report], coordinatorBusy: Bool) -> String? {
        guard !coordinatorBusy, !pending.isEmpty else { return nil }
        return message(pending)
    }

    /// A coordinator's threads, in the order they were listed.
    nonisolated static func threads(of coordinator: UUID, in sessions: [AgentSession]) -> [AgentSession] {
        sessions.filter { $0.coordinator == coordinator }
    }

    /// The threads whose approval or question waits on you: their own cards, relayed to the coordinator's chat.
    nonisolated static func relays(for coordinator: UUID, in sessions: [AgentSession]) -> [AgentSession] {
        threads(of: coordinator, in: sessions).filter { [.approval, .question].contains($0.status) }
    }

    /// What a session's role puts in its run's environment, read by Luna's
    /// MCP host for the tools it lists (`LunaMCPHost.Role`).
    nonisolated static func roleEnvironment(leads: Bool, coordinator: UUID?) -> [String: String] {
        if leads { return ["LUNA_ROLE": "coordinator"] }
        if coordinator != nil { return ["LUNA_ROLE": "thread"] }
        return [:]
    }
}
