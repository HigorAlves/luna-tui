import Foundation
import Observation

/// A VIP: named as they were picked, matched in Teams by their Microsoft id, or by email.
struct ChatPerson: Codable, Equatable, Hashable, Identifiable, Sendable {
    var name: String
    /// Lowercased; nil when Teams gave none.
    var email: String?
    var teamsId: String?

    init(name: String, email: String? = nil, teamsId: String? = nil) {
        self.name = name
        self.email = ChatPerson.normal(email)
        self.teamsId = teamsId?.isEmpty == true ? nil : teamsId
    }

    /// One key per person: what a token's × removes.
    var id: String {
        if let email { return "mail:\(email)" }
        if let teamsId { return "teams:\(teamsId)" }
        return "name:\(name)"
    }

    /// An email as both tools are compared on it: trimmed, lowercased, nil when blank.
    static func normal(_ email: String?) -> String? {
        guard let e = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !e.isEmpty else { return nil }
        return e
    }

    /// This person in Teams: their Microsoft id, or their email.
    func matches(teamsId id: String, email: String?) -> Bool {
        if let teamsId, teamsId == id { return true }
        if let mine = self.email, let theirs = ChatPerson.normal(email) { return mine == theirs }
        return false
    }

    /// Reachable in Teams: picked there, or an email Teams can match.
    var inTeams: Bool { teamsId != nil || email != nil }
}

/// Teams' priority rules: your VIPs, the always-P0 words and how long you give
/// yourself to reply. One value per Mac in defaults (`Preference.chatRules`).
struct ChatRules: Codable, Equatable, Sendable {
    /// The study's reply clocks: 10 m, 30 m, 1 h, 1 h.
    static let defaultReplyWithin: [ChatPriority: Int] = [.p0: 10, .p1: 30, .p2: 60, .p3: 60]
    /// The choices each priority's clock offers, in minutes; nil is off.
    static let replyChoices: [Int?] = [5, 10, 15, 30, 60, 120, 240, 480, 1440, nil]

    /// Never below P1.
    var vips: [ChatPerson] = []
    /// A message with one of these (any case, anywhere in it) is P0.
    var alwaysP0: [String] = []
    /// Minutes to reply, by priority; a missing one is off.
    var replyWithin: [ChatPriority: Int] = ChatRules.defaultReplyWithin

    init(vips: [ChatPerson] = [], alwaysP0: [String] = [], replyWithin: [ChatPriority: Int] = ChatRules.defaultReplyWithin) {
        self.vips = vips
        self.alwaysP0 = alwaysP0
        self.replyWithin = replyWithin
    }

    private enum CodingKeys: String, CodingKey { case vips, alwaysP0, replyWithin }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vips = (try? c.decodeIfPresent([ChatPerson].self, forKey: .vips)) ?? []
        alwaysP0 = (try? c.decodeIfPresent([String].self, forKey: .alwaysP0)) ?? []
        if let raw = try? c.decodeIfPresent([String: Int].self, forKey: .replyWithin) {
            replyWithin = Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in ChatPriority(rawValue: k).map { ($0, v) } })
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vips, forKey: .vips)
        try c.encode(alwaysP0, forKey: .alwaysP0)
        try c.encode(Dictionary(uniqueKeysWithValues: replyWithin.map { ($0.key.rawValue, $0.value) }), forKey: .replyWithin)
    }

    /// Fills in emails Teams learned for VIPs it picked without one. True when one changed.
    @discardableResult
    mutating func learnEmail(teamsId: String, email: String?) -> Bool {
        guard let e = ChatPerson.normal(email) else { return false }
        var changed = false
        for i in vips.indices where vips[i].email == nil {
            if vips[i].teamsId == teamsId { vips[i].email = e; changed = true }
        }
        return changed
    }

    /// Seconds to reply at a priority; nil when its clock is off.
    func replySeconds(_ p: ChatPriority) -> TimeInterval? {
        replyWithin[p].map { TimeInterval($0 * 60) }
    }
}

/// The rules value the Teams inbox and Focus read. Kept per Mac in defaults; never in the test host's (`defaults` nil there).
@MainActor
@Observable
final class ChatRulesStore {
    static let shared = ChatRulesStore(defaults: HookServer.isTestHost ? nil : .standard)

    private(set) var rules: ChatRules

    @ObservationIgnored private let defaults: UserDefaults?

    static let key = Preference.chatRules.rawValue

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let saved = defaults?.data(forKey: Self.key).flatMap({ try? JSONDecoder().decode(ChatRules.self, from: $0) }) {
            rules = saved
        } else {
            rules = ChatRules()
        }
    }

    func edit(_ change: (inout ChatRules) -> Void) {
        var next = rules
        change(&next)
        guard next != rules else { return }
        rules = next
        defaults?.set(try? JSONEncoder().encode(rules), forKey: Self.key)
    }
}
