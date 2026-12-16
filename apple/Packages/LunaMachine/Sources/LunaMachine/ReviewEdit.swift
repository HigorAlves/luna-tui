import Foundation

/// The review a person changes before the gate posts it. It starts from the machine's draft and
/// keeps what was changed apart from it, so each part can come back. Thread replies are never changed.
public struct ReviewEdit: Equatable, Sendable {
    public let draft: ReviewDraft
    public private(set) var event: ReviewDraft.Event
    public private(set) var body: String
    private var texts: [Int: String] = [:]
    private var removed: Set<Int> = []

    public init(_ draft: ReviewDraft) {
        self.draft = draft
        event = draft.event
        body = draft.body
    }

    /// A draft with an unreadable part is posted as the machine drafted it, so none of it is edited.
    public var isEditable: Bool { draft.unreadable.isEmpty }

    public var isEdited: Bool { isEventEdited || isBodyEdited || commentsEdited }
    public var isEventEdited: Bool { event != draft.event }
    public var isBodyEdited: Bool { body != draft.body }
    public var commentsEdited: Bool { !texts.isEmpty || !removed.isEmpty }

    public func isEdited(commentAt i: Int) -> Bool { texts[i] != nil }
    public func isRemoved(commentAt i: Int) -> Bool { removed.contains(i) }

    /// The text a comment has now; a removed one keeps its draft text.
    public func text(ofCommentAt i: Int) -> String { texts[i] ?? (draft.comments.indices.contains(i) ? draft.comments[i].body : "") }

    public mutating func setEvent(_ value: ReviewDraft.Event) {
        guard isEditable, value != .unknown else { return }
        event = value
    }

    public mutating func setBody(_ text: String) {
        guard isEditable else { return }
        body = text
    }

    public mutating func setComment(at i: Int, _ text: String) {
        guard isEditable, draft.comments.indices.contains(i) else { return }
        texts[i] = text == draft.comments[i].body ? nil : text
    }

    public mutating func remove(commentAt i: Int) {
        guard isEditable, draft.comments.indices.contains(i) else { return }
        removed.insert(i)
    }

    /// Brings back a comment's text and, if it was removed, the comment.
    public mutating func restore(commentAt i: Int) {
        texts[i] = nil
        removed.remove(i)
    }

    public mutating func restoreEvent() { event = draft.event }
    public mutating func restoreBody() { body = draft.body }
    public mutating func restoreAll() { self = ReviewEdit(draft) }

    /// The review as it would be posted now: what the confirm sheet shows in full.
    public var review: ReviewDraft {
        let comments = draft.comments.enumerated().compactMap { i, c -> ReviewDraft.Comment? in
            guard !removed.contains(i) else { return nil }
            return ReviewDraft.Comment(path: c.path, line: c.line, side: c.side, body: texts[i] ?? c.body, unsure: c.unsure)
        }
        return ReviewDraft(event: event, body: body, comments: comments, threadReplies: draft.threadReplies, unreadable: draft.unreadable)
    }

    /// Only what changed; nil when nothing did.
    public var edits: ReviewEdits? {
        guard isEdited else { return nil }
        return ReviewEdits(event: isEventEdited ? event : nil, body: isBodyEdited ? body : nil, comments: commentsEdited ? review.comments : nil)
    }
}

/// `edits` on `POST /tasks/{id}/decision`. A part left out stays as the machine drafted it; `comments`, when sent, replace the whole list.
public struct ReviewEdits: Encodable, Equatable, Sendable {
    public let event: ReviewDraft.Event?
    public let body: String?
    public let comments: [ReviewDraft.Comment]?

    private enum CodingKeys: String, CodingKey { case event, body, comments }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(event?.rawValue, forKey: .event)
        try c.encodeIfPresent(body, forKey: .body)
        try c.encodeIfPresent(comments?.map(Line.init), forKey: .comments)
    }

    private struct Line: Encodable {
        let path: String, line: Int, side: String?, body: String
        init(_ c: ReviewDraft.Comment) { (path, line, side, body) = (c.path, c.line, c.side, c.body) }
    }
}

/// A leading `[Suggestion]`, `[Nit]` or `[Blocker]` tag of a line comment. It is only read: the text is never changed.
public struct ReviewSeverity: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case blocker, suggestion, nit, question, other }
    public let kind: Kind
    /// The tag's own word, as written.
    public let label: String

    public static func parse(_ body: String) -> ReviewSeverity? {
        let text = body.drop { $0.isWhitespace }
        guard text.first == "[", let close = text.firstIndex(of: "]") else { return nil }
        let word = text[text.index(after: text.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty, word.count <= 20, word.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" }) else { return nil }
        let kind: Kind = switch word.lowercased().replacingOccurrences(of: "-", with: " ") {
        case "blocker", "critical", "must fix": .blocker
        case "suggestion", "should fix", "fix", "major": .suggestion
        case "nit", "nitpick", "minor": .nit
        case "question": .question
        default: .other
        }
        return ReviewSeverity(kind: kind, label: word)
    }
}
