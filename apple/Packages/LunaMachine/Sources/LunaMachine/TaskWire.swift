import Foundation

/// A machine task, the part Luna reads for a PR task: its state, whether it waits on you, and
/// what the gate would do (a review's verdict, body and line comments). The rest of a task is
/// the Tasks scope's.
public struct MachineTask: Decodable, Equatable, Sendable, Identifiable {
    public struct Source: Decodable, Equatable, Sendable {
        public let kind: String
        public let repo: String?
        public let number: Int?
    }

    public struct Gate: Decodable, Equatable, Sendable {
        /// The open approval's id: sent back with a decision, so it answers this gate and no later one.
        public let id: String?
        public let state: String
        /// The review the gate would post, when it carries one. What of it can't be read is named in `unreadable`.
        public let review: ReviewDraft?
        /// On an escalated task's gate, what it was decided as (`head_moved`, …).
        public let escalation: String?

        enum CodingKeys: String, CodingKey { case id, state, requested }
        struct Requested: Decodable { let actions: [Action]? }
        private struct Escalated: Decodable { let escalation: String? }
        struct Action: Decodable {
            let kind: String
            let payload: ReviewDraft?
            enum CodingKeys: String, CodingKey { case kind, payload }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                kind = try c.decode(String.self, forKey: .kind)
                payload = kind == "pr_review_post" ? (try? c.decode(ReviewDraft.self, forKey: .payload)) ?? .unread : nil
            }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try? c.decodeIfPresent(String.self, forKey: .id)
            state = try c.decode(String.self, forKey: .state)
            review = Self.review(in: c, forKey: .requested)
            escalation = (try? c.decodeIfPresent(Escalated.self, forKey: .requested))?.escalation
        }

        /// The review in what a gate (or its approval) asks. What can't be read may carry one, so it
        /// is never read as none.
        static func review<Key: CodingKey>(in c: KeyedDecodingContainer<Key>, forKey key: Key) -> ReviewDraft? {
            do {
                let requested = try c.decodeIfPresent(Requested.self, forKey: key)
                return requested?.actions?.first { $0.kind == "pr_review_post" }?.payload
            } catch {
                return .unread
            }
        }

        public init(id: String? = nil, state: String, review: ReviewDraft?, escalation: String? = nil) {
            self.escalation = escalation
            self.id = id
            self.state = state
            self.review = review
        }
    }

    public let id: String
    public let title: String
    public let state: String
    public let route: String
    public let waitingOnYou: Bool
    public let spentUsd: Double?
    /// Whether a stage runs right now; nil when the machine doesn't say it in a way this build reads.
    public let running: Bool?
    public let updatedAt: String
    public let source: Source?
    public let gate: Gate?
    /// Why it stopped, in the machine's words (an escalation's reason).
    public let reason: String?
    /// The stage a stuck task runs again when retried.
    public let resumeTo: String?
    /// Its place in the machine's sequence of changes: a higher one is newer. Nil from a machine that sends none.
    public private(set) var seq: Int?
    /// The whole of it, for the board; nil from a machine that says no columns yet.
    public private(set) var ticket: MachineTicket?

    enum CodingKeys: String, CodingKey { case id, title, state, route, waitingOnYou, running, spentUsd, updatedAt, source, gate, reason, resumeTo, seq }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        state = try c.decode(String.self, forKey: .state)
        route = try c.decode(String.self, forKey: .route)
        waitingOnYou = try c.decodeIfPresent(Bool.self, forKey: .waitingOnYou) ?? false
        running = try? c.decodeIfPresent(Bool.self, forKey: .running)
        spentUsd = try c.decodeIfPresent(Double.self, forKey: .spentUsd)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        // A source of a kind this build doesn't know reads as none, never a failed task.
        source = try? c.decodeIfPresent(Source.self, forKey: .source)
        // A gate that can't be read may carry a review: said, never taken for no gate.
        do { gate = try c.decodeIfPresent(Gate.self, forKey: .gate) } catch { gate = Gate(state: state, review: .unread) }
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        resumeTo = try? c.decodeIfPresent(String.self, forKey: .resumeTo)
        seq = try? c.decodeIfPresent(Int.self, forKey: .seq)
        ticket = try? MachineTicket(from: decoder)
        if ticket?.column == .unknown { ticket = nil }
    }

    /// The same task with its message's seq, when it names one.
    func numbered(_ seq: Int?) -> MachineTask {
        var task = self
        task.seq = seq ?? self.seq
        task.ticket = ticket?.numbered(seq)
        return task
    }

    /// Ended: nothing moves it again.
    public var isOver: Bool { ["closed", "archived"].contains(state) }
    /// Stopped short, waiting on a person to retry or end it.
    public var isStuck: Bool { ["escalated", "paused_rate_limit"].contains(state) }
    /// It stopped while posting its approved review.
    public var stoppedPosting: Bool { isStuck && resumeTo == "shipping" }
    /// The PR's head moved after the draft was read, so the machine won't post it: only a new review.
    public var headMoved: Bool { stoppedPosting && gate?.escalation == "head_moved" }
    /// Retrying it posts the approved review to GitHub.
    public var retryPostsReview: Bool { stoppedPosting && !headMoved }
    /// Sending it back runs the review again and posts nothing: a review escalated while posting.
    public var canReviewAgain: Bool { route == "review" && state == "escalated" && resumeTo == "shipping" }

    /// A PR task's PR, "owner/name#42", the id Luna's PRs carry.
    public var pullRequestID: String? {
        guard let source, source.kind == "github_pr", let repo = source.repo, let number = source.number else { return nil }
        return "\(repo)#\(number)"
    }

    /// A PR task: ci_fix, review or address.
    public var isPRTask: Bool { ["ci_fix", "review", "address"].contains(route) }
}

/// The review a gate would post: GitHub's event, the body, the line comments and the replies on
/// the threads. Approving posts all of it, so a part that can't be read is named in `unreadable`,
/// never taken for an empty one.
public struct ReviewDraft: Decodable, Equatable, Sendable {
    public enum Event: String, LenientEnum { case approve = "APPROVE", requestChanges = "REQUEST_CHANGES", comment = "COMMENT", unknown }
    public struct Comment: Codable, Equatable, Sendable {
        public let path: String
        public let line: Int
        /// "LEFT" is the old side of the diff, "RIGHT" (or none) the new one.
        public let side: String?
        public let body: String
        /// The reviewer wasn't sure of it; the gate's mark only.
        public let unsure: Bool?

        public init(path: String, line: Int, side: String? = nil, body: String, unsure: Bool? = nil) {
            self.path = path
            self.line = line
            self.side = side
            self.body = body
            self.unsure = unsure
        }
    }
    /// A reply on one of the reviewer's threads, and whether the thread is resolved after it.
    public struct ThreadReply: Decodable, Equatable, Sendable {
        public let threadId: String
        public let body: String
        public let resolve: Bool
        public let path: String?
        public let line: Int?

        public init(threadId: String, body: String, resolve: Bool, path: String? = nil, line: Int? = nil) {
            self.threadId = threadId
            self.body = body
            self.resolve = resolve
            self.path = path
            self.line = line
        }

        enum CodingKeys: String, CodingKey { case threadId, body, resolve, path, line }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            threadId = try c.decode(String.self, forKey: .threadId)
            body = try c.decode(String.self, forKey: .body)
            resolve = try c.decodeIfPresent(Bool.self, forKey: .resolve) ?? false
            path = try c.decodeIfPresent(String.self, forKey: .path)
            line = try c.decodeIfPresent(Int.self, forKey: .line)
        }
    }
    public let event: Event
    public let body: String
    public let comments: [Comment]
    public let threadReplies: [ThreadReply]
    /// The parts this build couldn't read ("verdict", "body", "line comments", "thread replies",
    /// or "review" for the whole of it). Not empty: what would be posted isn't all shown.
    public let unreadable: [String]

    /// A review none of which can be read.
    static let unread = ReviewDraft(event: .unknown, body: "", comments: [], unreadable: ["review"])

    enum CodingKeys: String, CodingKey { case event, body, comments, threadReplies }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var missed: [String] = []
        event = (try? c.decode(Event.self, forKey: .event)) ?? .unknown
        if event == .unknown { missed.append("verdict") }
        do { body = try c.decodeIfPresent(String.self, forKey: .body) ?? "" } catch { body = ""; missed.append("body") }
        do { comments = try c.decodeIfPresent([Comment].self, forKey: .comments) ?? [] } catch { comments = []; missed.append("line comments") }
        do { threadReplies = try c.decodeIfPresent([ThreadReply].self, forKey: .threadReplies) ?? [] } catch { threadReplies = []; missed.append("thread replies") }
        unreadable = missed
    }

    public init(event: Event, body: String, comments: [Comment], threadReplies: [ThreadReply] = [], unreadable: [String] = []) {
        self.event = event
        self.body = body
        self.comments = comments
        self.threadReplies = threadReplies
        self.unreadable = unreadable
    }
}

/// `POST /tasks/{id}/decision`'s answer to a gate.
public enum TaskDecision: String, Sendable { case approved, changesRequested = "changes_requested", rejected, sentBack = "sent_back" }
