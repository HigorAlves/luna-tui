import Foundation

/// Settings → Focus's one list: whether focus is quiet, and what gets
/// through it (docs/design/island/island-redesign.html, "Focus" · running).
///
/// Quiet focus holds approvals and questions as well as messages: they wait
/// in the count and the notch stays shut until the break. Held means not
/// shown, never answered or dropped: a request stays in `HookServer`'s one
/// queue, a terminal session's still goes back to its terminal when the mod
/// gives up on it (`heldReplyTimeout`), as it always does. The VIPs and the
/// always-P0 words are Teams' (`ChatRulesStore`): this list only
/// says whether they get through.
struct FocusRules: Codable, Equatable, Sendable {
    /// Approvals and questions wait for the break too.
    var quiet = false
    /// A P0 message is said during focus.
    var p0Messages = true
    /// A VIP's message is said during focus.
    var vips = true
    /// An agent held this long opens the notch, so a run beside you never stalls for a whole focus.
    var blockedAgents = true
    var blockedMinutes = 10
    /// A meeting this close opens the notch on it.
    var meetingsSoon = true
    var meetingMinutes = 5

    init(quiet: Bool = false, p0Messages: Bool = true, vips: Bool = true, blockedAgents: Bool = true,
         blockedMinutes: Int = 10, meetingsSoon: Bool = true, meetingMinutes: Int = 5) {
        self.quiet = quiet; self.p0Messages = p0Messages; self.vips = vips; self.blockedAgents = blockedAgents
        self.blockedMinutes = blockedMinutes; self.meetingsSoon = meetingsSoon; self.meetingMinutes = meetingMinutes
    }

    private enum CodingKeys: String, CodingKey {
        case quiet, p0Messages, vips, blockedAgents, blockedMinutes, meetingsSoon, meetingMinutes
    }

    /// Each field with its default when missing or unreadable: one new rule never loses the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FocusRules()
        quiet = (try? c.decodeIfPresent(Bool.self, forKey: .quiet)) ?? d.quiet
        p0Messages = (try? c.decodeIfPresent(Bool.self, forKey: .p0Messages)) ?? d.p0Messages
        vips = (try? c.decodeIfPresent(Bool.self, forKey: .vips)) ?? d.vips
        blockedAgents = (try? c.decodeIfPresent(Bool.self, forKey: .blockedAgents)) ?? d.blockedAgents
        blockedMinutes = max(1, (try? c.decodeIfPresent(Int.self, forKey: .blockedMinutes)) ?? d.blockedMinutes)
        meetingsSoon = (try? c.decodeIfPresent(Bool.self, forKey: .meetingsSoon)) ?? d.meetingsSoon
        meetingMinutes = max(1, (try? c.decodeIfPresent(Int.self, forKey: .meetingMinutes)) ?? d.meetingMinutes)
    }

    /// The running view's "LETS THROUGH" tokens, in the board's words.
    var tokens: [String] {
        var out: [String] = []
        if p0Messages { out.append("P0 messages") }
        if vips { out.append("VIPs") }
        if blockedAgents { out.append("an agent blocked \(blockedMinutes) m+") }
        if meetingsSoon { out.append("meetings in \(meetingMinutes) m") }
        return out
    }
}
