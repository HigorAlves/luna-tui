import Foundation

/// What a message is about.
enum ChatCategory: String, Codable, CaseIterable, Sendable {
    case blocker, decision, question, request, fyi, social, automated
}

/// Who decided an item's triage.
enum ChatTriageSource: String, Codable, Sendable {
    case rules, model, you
}

/// An item's priority, what it is, whether it asks you for a reply, and in
/// memory only, the words: a summary, why, a draft.
struct ChatTriage: Equatable, Sendable {
    var priority: ChatPriority
    var category: ChatCategory
    var expectsReply: Bool
    var summary: String
    var why: String
    var by: ChatTriageSource
    var draft: String? = nil
    /// Set by your hand: no rule or model moves it again.
    var overridden = false
}

/// Where an item sits.
enum ChatSplit: String, Codable, CaseIterable, Sendable {
    case needsReply, waitingOnOthers, decide, fyi, snoozed, done

    /// The study's group names.
    var title: String {
        switch self {
        case .needsReply: "Needs a reply"
        case .waitingOnOthers: "Waiting on others"
        case .decide: "Decide"
        case .fyi: "For your information"
        case .snoozed: "Snoozed"
        case .done: "Done"
        }
    }
}

/// A line worth saying about one item: what the buddy says of it.
struct ChatNotice: Equatable, Sendable {
    enum Kind: Int, Equatable, Sendable { case reopened = 0, overdue = 1, urgent = 2 }
    var itemId: String
    var kind: Kind
    var priority: ChatPriority?
    var text: String
    /// From one of your VIPs: what Settings → Focus may let through a focus.
    var vip = false
}

/// A person's or an app's name, as the chat tabs show it.
enum ChatName {
    /// "MK" for Mika Kato, "GH" for GitHub: the row's tile.
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" || $0 == "-" })
        if words.count >= 2 { return String([words[0].first, words[1].first].compactMap { $0 }).uppercased() }
        // One word: its capitals when it has two (GitHub → GH), else its first two letters.
        let capitals = name.filter(\.isUppercase)
        if capitals.count >= 2 { return String(capitals.prefix(2)) }
        return String(name.prefix(2)).uppercased()
    }

    /// "Mika", for "Mika is a VIP".
    static func first(_ name: String) -> String { name.split(separator: " ").first.map(String.init) ?? name }
}
