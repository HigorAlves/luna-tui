import Foundation
import Observation

/// A comment on lines of a session's diff (the inspector's Changes): what
/// kind of answer it wants, where it points, and what the user wrote. It is
/// about this session's work and stays in Luna; nothing goes to GitHub.
struct ReviewComment: Identifiable, Equatable, Sendable {
    /// What the agent should do with it.
    enum Kind: String, CaseIterable, Sendable {
        case fix, question, nit, explain

        var label: String {
            switch self {
            case .fix: "Fix"
            case .question: "Question"
            case .nit: "Nit"
            case .explain: "Explain"
            }
        }

        /// The kind's chip in the comment box.
        var symbol: String {
            switch self {
            case .fix: "hammer"
            case .question: "questionmark.circle"
            case .nit: "minus"
            case .explain: "doc"
            }
        }

        /// The tag in the tray and in the message: "FIX", "ASK".
        var tag: String {
            switch self {
            case .fix: "FIX"
            case .question: "ASK"
            case .nit: "NIT"
            case .explain: "EXPLAIN"
            }
        }
    }

    var id = UUID()
    /// The file's whole path, as the edit named it.
    let path: String
    /// The lines' numbers on the new side, when the diff had them.
    let lines: ClosedRange<Int>?
    /// The first line commented on, so the agent finds it without numbers.
    let excerpt: String
    var kind: Kind
    var text: String
    /// Which edit and which of its lines, so the note sits under them and
    /// Edit opens the box on them again.
    var anchor: Anchor? = nil

    /// A comment on a doc (the inspector's Docs): the block it sits on and
    /// the version it was made on. Addressed by block, not line, so it still
    /// points right after a rewrite; `lines` only places it in Source.
    var doc: DocPlace? = nil

    struct DocPlace: Equatable, Sendable {
        /// "Step 4", or the heading path for prose (`DocBlocks`).
        let anchor: String
        let version: Int
    }

    struct Anchor: Equatable, Sendable {
        /// The edit's tool id.
        let edit: String
        /// Indices into its diff.
        let indices: ClosedRange<Int>
    }

    /// "HookServer.swift:456–458", or the name alone without numbers.
    var place: String {
        let name = (path as NSString).lastPathComponent
        if let doc { return "\(name) › \(doc.anchor)" }
        guard let lines else { return name }
        return lines.count == 1 ? "\(name):\(lines.lowerBound)" : "\(name):\(lines.lowerBound)–\(lines.upperBound)"
    }
}

/// Where a review goes. Every way goes through the session itself: Luna never
/// runs a second agent of its own.
enum ReviewDestination: String, CaseIterable, Sendable {
    case now, nextTurn, subagent, fork

    var label: String {
        switch self {
        case .now: "This session, now"
        case .nextTurn: "This session, next turn"
        case .subagent: "A subagent"
        case .fork: "A new session (fork)"
        }
    }

    var detail: String {
        switch self {
        case .now: "Joins the turn under way (⌘↩ steer), or starts one"
        case .nextTurn: "Queued until the agent finishes what it's doing"
        case .subagent: "The session hands the review to a subagent and keeps working"
        case .fork: "Same conversation and folder; this one is left alone"
        }
    }

    /// Its row in the tray.
    var symbol: String {
        switch self {
        case .now: "arrow.right.to.line"
        case .nextTurn: "clock"
        case .subagent: "point.topleft.down.to.point.bottomright.curvepath"
        case .fork: "arrow.triangle.branch"
        }
    }

    /// Codex has no subagent to hand it to.
    nonisolated static func offered(for kind: AgentKind) -> [ReviewDestination] {
        allCases.filter { $0 != .subagent || kind == .claudeCode }
    }

    /// Whether it joins a turn under way rather than waiting for the next.
    var steers: Bool { self != .nextTurn }
}

enum DiffReview {
    /// The message the agent gets: what each kind asks, then each comment,
    /// numbered, with its file, lines and first line quoted.
    nonisolated static func message(_ comments: [ReviewComment], root: URL, to destination: ReviewDestination) -> String {
        let rootPath = root.standardizedFileURL.path
        var out = destination == .subagent
            ? "Hand this review to a subagent (the Agent tool) and keep working on what you are doing; tell me what it changed when it is done.\n\n"
            : ""
        out += "Review of your changes. For each item: Fix = change the code, Nit = optional, Question and Explain = answer, don't edit.\n"
        return out + items(comments, root: rootPath)
    }

    /// A pending plan's review, as the words of the deny that keeps Claude
    /// planning (`HookServer.decide(_:for:message:)`).
    nonisolated static func planReview(_ comments: [ReviewComment], root: URL) -> String {
        "Not yet: revise the plan with this review, rewrite the plan file, then ask again. "
            + "Fix = change the plan, Nit = optional, Question and Explain = answer in the plan or your reply.\n"
            + items(comments, root: root.standardizedFileURL.path)
    }

    /// Each comment, numbered: its file and lines (a doc's block instead), the first line quoted, the words.
    nonisolated private static func items(_ comments: [ReviewComment], root rootPath: String) -> String {
        var out = ""
        for (i, c) in comments.enumerated() {
            let path = ChangeTree.relative(c.path, to: rootPath)
            let place = c.doc.map { " › \($0.anchor)" }
                ?? c.lines.map { $0.count == 1 ? " L\($0.lowerBound)" : " L\($0.lowerBound)–\($0.upperBound)" } ?? ""
            out += "\n\(i + 1). [\(c.kind.label)] \(path)\(place)\n"
            if !c.excerpt.isEmpty { out += "> \(c.excerpt)\n" }
            out += c.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        }
        return out
    }

    /// The new-side numbers and the first line of a selection of a diff's
    /// lines (indices into it); the numbers only when every line selected
    /// that has one agrees, removed lines counting where they were.
    nonisolated static func span(_ lines: [DiffLine], selected: ClosedRange<Int>) -> (lines: ClosedRange<Int>?, excerpt: String) {
        let numbered = NumberedDiff.numbered(lines)
        let picked = selected.clamped(to: 0...max(0, numbered.count - 1))
        let numbers = picked.compactMap { numbered.indices.contains($0) ? (numbered[$0].new ?? numbered[$0].old) : nil }
        let excerpt = picked.lazy.compactMap { numbered.indices.contains($0) ? numbered[$0].0.text : nil }
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let range = numbers.min().flatMap { lo in numbers.max().map { lo...$0 } }
        return (range, String(excerpt.prefix(120)))
    }

    /// "Suggest code": the selected lines as they read now (removed lines
    /// left out), in a fenced block the user edits into what they want.
    nonisolated static func suggestion(_ lines: [DiffLine], selected: ClosedRange<Int>) -> String {
        let picked = selected.clamped(to: 0...max(0, lines.count - 1))
        let body = lines.indices.contains(picked.lowerBound)
            ? lines[picked].filter { $0.mark == .added || $0.mark == .same }.map(\.text) : []
        return "```suggestion\n" + body.joined(separator: "\n") + "\n```"
    }

    /// The comments already in the review for one edit, by the diff line
    /// they sit under (the last of theirs).
    nonisolated static func notes(_ comments: [ReviewComment], edit: String) -> [Int: [ReviewComment]] {
        var out: [Int: [ReviewComment]] = [:]
        for c in comments { if let a = c.anchor, a.edit == edit { out[a.indices.upperBound, default: []].append(c) } }
        return out
    }

    /// "L412–413", "L88", or nothing without numbers.
    nonisolated static func lines(_ range: ClosedRange<Int>?) -> String? {
        range.map { $0.count == 1 ? "L\($0.lowerBound)" : "L\($0.lowerBound)–\($0.upperBound)" }
    }

    /// "3 comments · 2 files".
    nonisolated static func summary(_ comments: [ReviewComment]) -> String {
        let files = Set(comments.map(\.path)).count
        return "\(comments.count) comment\(comments.count == 1 ? "" : "s") · \(files) file\(files == 1 ? "" : "s")"
    }
}

/// The comments collected before a review is sent, per session. Kept while
/// the window is open, across tabs and files, like `IslandDrafts`; never stored.
@MainActor @Observable
final class ReviewTray {
    static let shared = ReviewTray()
    init() {}
    private(set) var comments: [UUID: [ReviewComment]] = [:]
    /// A doc's comments that went, kept so its next version can say what
    /// became of each (Addressed, Outdated); Resolve puts one away.
    private(set) var sent: [UUID: [ReviewComment]] = [:]

    func add(_ comment: ReviewComment, for session: UUID) { comments[session, default: []].append(comment) }
    func remove(_ id: UUID, for session: UUID) { comments[session]?.removeAll { $0.id == id } }
    func clear(_ session: UUID) { comments[session] = nil }
    /// The review with one comment taken out, for the plan's answers that send part of it.
    func take(_ ids: Set<UUID>, for session: UUID) -> [ReviewComment] {
        let taken = comments[session]?.filter { ids.contains($0.id) } ?? []
        comments[session]?.removeAll { ids.contains($0.id) }
        if comments[session]?.isEmpty == true { comments[session] = nil }
        sent[session, default: []] += taken.filter { $0.doc != nil }
        return taken
    }

    /// The gathered review goes where the user chose; the tray empties only
    /// once it went, and only of what went: a send that fails keeps them all.
    func send(for session: UUID, _ deliver: ([ReviewComment]) async -> Bool) async {
        guard let review = comments[session], !review.isEmpty, await deliver(review) else { return }
        let went = Set(review.map(\.id))
        comments[session]?.removeAll { went.contains($0.id) }
        if comments[session]?.isEmpty == true { comments[session] = nil }
        sent[session, default: []] += review.filter { $0.doc != nil }
    }

    func resolve(_ id: UUID, for session: UUID) { sent[session]?.removeAll { $0.id == id } }
}
