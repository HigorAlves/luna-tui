import Foundation

/// The Digest line on return (NotchDecisions 7): one line on Home saying
/// what happened while you were away — sessions that finished, pull requests
/// that moved, messages the buddy held. Pure: `IslandState.digest` notes what
/// Luna already knows as it happens; the island's mode and view, and the
/// user's presence, say when you were away.
///
/// Only the user's presence counts. The island opening by itself (an
/// approval opening the Inbox, its release putting the card away onto Home)
/// is seen by nobody: it neither ends an absence nor says the line. You are
/// here once you open the island yourself or the pointer comes onto it; you
/// were away when you had not been here for `absence`. The line covers what
/// came after Home was last seen, and is said on Home once.
struct HomeDigest: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A session finished: its project's name.
        case finished(String)
        /// A pull request moved, in GitHub's words: "#27 is ready to merge".
        case pullRequest(String)
        /// A message the buddy held back (during focus, over a question).
        case held
    }

    struct Entry: Equatable, Sendable {
        let kind: Kind
        let at: Date
    }

    /// What the line covers: from Home last seen to the user's return.
    struct Away: Equatable, Sendable {
        let from: Date
        let to: Date
    }

    /// How long you must have been away for coming back to be a return.
    static let absence: TimeInterval = 20 * 60
    /// What is kept: a day, fifty entries at most.
    static let keep: TimeInterval = 24 * 3600
    static let keepCount = 50

    private(set) var entries: [Entry] = []
    /// When the user was last here, on any view of the open island.
    private(set) var seenAt: Date
    /// When Home was last seen: the line says what came after it.
    private(set) var homeSeenAt: Date
    /// A return Home has not said yet; kept across tabs and closings until it has.
    private(set) var due: Away? = nil
    /// The island is open; open on Home.
    private(set) var open = false
    private(set) var onHome = false
    /// The pointer is on the island, open or closed.
    private(set) var pointerIn = false
    /// The user has been here during this opening.
    private(set) var watched = false

    init(seenAt: Date = Date()) {
        self.seenAt = seenAt
        homeSeenAt = seenAt
    }

    mutating func note(_ kind: Kind, at: Date = Date()) {
        entries.append(Entry(kind: kind, at: at))
        entries.removeAll { at.timeIntervalSince($0.at) > Self.keep }
        if entries.count > Self.keepCount { entries.removeFirst(entries.count - Self.keepCount) }
    }

    /// The island's mode or view changed (`IslandState.setMode`, `setView`).
    /// While the user is here, each change moves their last-seen mark; Home
    /// left after being seen has said its line.
    mutating func island(open: Bool, home: Bool, at: Date = Date()) {
        let home = open && home
        guard open != self.open || home != onHome else { return }
        if watched {
            seenAt = at
            if onHome { homeSeenAt = at; due = nil }
        }
        let opening = open && !self.open
        self.open = open
        onHome = home
        if !open { watched = false }
        // Opened under the pointer (a click on the closed island): the user is here.
        if opening, pointerIn { arrive(at) }
    }

    /// The user opened the island themselves, with the pointer elsewhere:
    /// the hotkey, the menu.
    mutating func looked(at: Date = Date()) {
        guard open, !watched else { return }
        arrive(at)
    }

    /// The pointer came onto the island, or left it. Arriving on an open
    /// island is the user coming to it.
    mutating func pointer(_ inside: Bool, at: Date = Date()) {
        pointerIn = inside
        if inside { looked(at: at) }
    }

    private mutating func arrive(_ at: Date) {
        watched = true
        if at.timeIntervalSince(seenAt) >= Self.absence { due = Away(from: homeSeenAt, to: at) }
        seenAt = at
    }

    /// The line, while Home shows it to the user; nil when nothing happened,
    /// or there was no absence.
    var line: String? {
        guard onHome, watched, let due else { return nil }
        return Self.line(entries.filter { $0.at > due.from && $0.at <= due.to })
    }

    /// "While you were away: luna finished · #27 is ready to merge · 3 messages held".
    nonisolated static func line(_ entries: [Entry]) -> String? {
        var finished: [String] = [], prs: [String] = [], held = 0
        for e in entries {
            switch e.kind {
            case .finished(let name): finished.append(name)
            case .pullRequest(let words): prs.append(words)
            case .held: held += 1
            }
        }
        var parts: [String] = []
        let names = Array(NSOrderedSet(array: finished)) as? [String] ?? finished
        switch names.count {
        case 0: break
        case 1: parts.append(finished.count == 1 ? "\(names[0]) finished" : "\(names[0]) finished \(finished.count) turns")
        default: parts.append("\(finished.count) sessions finished")
        }
        switch prs.count {
        case 0: break
        case 1: parts.append(prs[0])
        default: parts.append("\(prs.count) pull requests moved")
        }
        if held > 0 { parts.append(held == 1 ? "1 message held" : "\(held) messages held") }
        return parts.isEmpty ? nil : "While you were away: " + parts.joined(separator: " · ")
    }
}
