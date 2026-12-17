import Foundation

/// What gets through a focus, pure (`FocusRules`, Settings → Focus).
///
/// Every focus holds the buddy's lines (GitHub's, Slack's, Teams', the
/// plan's), as it always did; P0 messages and VIPs get through it when the
/// rules say so. Quiet focus also holds approvals and questions: they stay
/// in `HookServer`'s queue, the notch does not open or sound for them, and
/// they are shown once: at the recap's "See the N held", when the focus is
/// stopped or quiet switched off, or once one has waited `blockedMinutes`.
enum FocusGate {
    /// Whether an approval or a question waits for the break instead of opening the notch.
    nonisolated static func holdsRequests(_ rules: FocusRules, focusing: Bool) -> Bool {
        rules.quiet && focusing
    }

    /// A request held this long gets through: an agent blocked over its minutes.
    nonisolated static func requestGetsThrough(heldSince: Date, now: Date, rules: FocusRules) -> Bool {
        rules.blockedAgents && now.timeIntervalSince(heldSince) >= TimeInterval(rules.blockedMinutes) * 60
    }

    /// When the oldest held request gets through; nil with none held or the rule off.
    nonisolated static func releaseAt(heldSince: [Date], rules: FocusRules) -> Date? {
        guard rules.blockedAgents, let oldest = heldSince.min() else { return nil }
        return oldest.addingTimeInterval(TimeInterval(rules.blockedMinutes) * 60)
    }

    /// A message said during focus: a P0, or a VIP's.
    nonisolated static func messageGetsThrough(priority: ChatPriority?, vip: Bool, rules: FocusRules) -> Bool {
        (rules.p0Messages && priority == .p0) || (rules.vips && vip)
    }

    /// The next meeting quiet focus lets through: the soonest timed event still
    /// to start and not `said` already, and the moment it does (its start
    /// less the rule's minutes). A long focus finds its second meeting.
    nonisolated static func meetingAlert(events: [CalendarEventItem], now: Date, rules: FocusRules,
                                         said: Set<String> = []) -> (id: String, at: Date)? {
        guard rules.meetingsSoon else { return nil }
        let lead = TimeInterval(rules.meetingMinutes) * 60
        return events.filter { !$0.isAllDay && $0.startDate > now && !said.contains($0.id) }
            .min { $0.startDate < $1.startDate }
            .map { ($0.id, max(now, $0.startDate.addingTimeInterval(-lead))) }
    }

    /// As a focus ends, whether the island opens on its recap: yes with no
    /// request pending, or when what is pending is what quiet focus held
    /// (the recap's "See the N held" opens the Inbox on it); a request
    /// already up from before stays up.
    nonisolated static func recapOpens(requestPending: Bool, heldWaiting: Int) -> Bool {
        !requestPending || heldWaiting > 0
    }

    /// The bubble's note beside the timer: "3 held"; nil when nothing is held.
    nonisolated static func note(held: Int) -> String? {
        held > 0 ? "\(held) held" : nil
    }

    /// The header's words while a quiet focus runs: "quiet · 3 held", "quiet".
    nonisolated static func headerWords(quiet: Bool, held: Int) -> String? {
        guard quiet else { return nil }
        return held > 0 ? "quiet · \(held) held" : "quiet"
    }
}
