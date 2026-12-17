import Foundation

/// A draft the manager's agents wrote (`GET /compliance/drafts`), waiting for a tap before it leaves the
/// machine. `kind` and `status` stay text: a later machine adds some, shown as it says them.
public struct ComplianceDraft: Decodable, Equatable, Sendable, Identifiable {
    /// Where an approved draft goes.
    public struct Target: Decodable, Equatable, Sendable {
        public let label: String
        enum CodingKeys: String, CodingKey { case kind, repo, path, channel, key, project, org, period, tag }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func said(_ key: CodingKeys) -> String { OpsText.line(c.lenient(String.self, key) ?? "", max: 120) }
            let kind = said(.kind)
            let text = switch kind {
            case "wiki": "\(said(.repo)) wiki › \(said(.path))"
            case "slack_thread": "a thread in Slack \(said(.channel))"
            case "slack_channel": "Slack \(said(.channel))"
            case "jira_comment": "a comment on \(said(.key))"
            case "jira_actions": "issues in \(said(.project))"
            case "answer_bank": "\(said(.repo)) answer bank"
            case "access_slices": "\(said(.org)) access review \(said(.period))"
            case "github_release": "\(said(.repo)) release \(said(.tag))"
            default: ([OpsText.words(kind)] + [said(.repo), said(.path), said(.channel), said(.key), said(.project), said(.org), said(.tag)]).filter { !$0.isEmpty }.joined(separator: " ")
            }
            label = text.trimmingCharacters(in: .whitespaces)
        }
    }

    public struct Step: Decodable, Equatable, Sendable {
        public let at: String
        public let did: String
        public let from: String
        enum CodingKeys: String, CodingKey { case at, did, from }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            at = c.lenient(.at) ?? ""
            did = OpsText.line(c.lenient(.did) ?? "", max: 40)
            from = OpsText.line(c.lenient(.from) ?? "", max: 60)
        }
    }

    public let id: String
    public let kind: String
    public let repo: OpsRepo
    public let title: String
    public let period: String?
    public let summary: String
    public let text: String
    /// The machine's own words, beside the person's edit.
    public let original: String?
    public let status: String
    /// Goes back with the tap: a draft that changed since it was read is refused.
    public let hash: String
    public let targets: [Target]
    public let history: [Step]
    /// Why the last tap failed.
    public let error: String?
    public let updatedAt: String

    enum CodingKeys: String, CodingKey { case id, kind, repo, title, period, summary, text, original, status, hash, targets, history, error, updatedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.lenient(.kind) ?? ""
        repo = c.lenient(.repo) ?? OpsRepo("")
        title = OpsText.line(c.lenient(.title) ?? "")
        period = c.lenient(String.self, .period).map { OpsText.line($0, max: 40) }
        summary = OpsText.line(c.lenient(.summary) ?? "")
        text = OpsText.block(c.lenient(.text) ?? "")
        original = c.lenient(String.self, .original).map(OpsText.block)
        status = c.lenient(.status) ?? ""
        hash = try c.decode(String.self, forKey: .hash)
        targets = c.list(.targets)
        history = c.list(.history)
        error = c.lenient(String.self, .error).map { OpsText.line($0) }
        updatedAt = c.lenient(.updatedAt) ?? ""
    }

    public var isWaiting: Bool { status == "waiting" || status == "edited" }
    /// Posted or ignored: history.
    public var isSettled: Bool { status == "posted" || status == "ignored" }
    public var kindLabel: String { OpsText.words(kind) }
    public var statusLabel: String { OpsText.words(status) }
    /// Every place a tap sends it, named before it.
    public var goesTo: String { targets.isEmpty ? "nowhere the Harness named" : OpsText.list(targets.map(\.label)) }

    /// Why it can't be answered from another repository's wiki.
    public var repoOff: String? {
        kind != "questionnaire" ? "only a questionnaire has a repository to pick" : isWaiting ? nil : "nothing waiting on it"
    }

    private var rank: Int { isWaiting ? 0 : status == "posted" ? 2 : status == "ignored" ? 3 : 1 }

    /// By kind; in one, what waits (newest period first), what is posting, then what is settled.
    public static func sections(_ drafts: [ComplianceDraft], matching query: String = "") -> [OpsSection<ComplianceDraft>] {
        let shown = drafts.filter { OpsText.matches(query, [$0.title, $0.summary, $0.repo.label, $0.kindLabel, $0.period ?? ""]) }
        return Dictionary(grouping: shown, by: \.kind).sorted { $0.key < $1.key }.map { _, items in
            OpsSection(title: items[0].kindLabel, items: items.sorted { a, b in
                if a.rank != b.rank { return a.rank < b.rank }
                // A period sorts as text (2026-10, 2026-Q4, 2026-W46); none comes after one.
                if a.period != b.period { return (a.period ?? "") > (b.period ?? "") }
                return (a.repo.raw, a.id) < (b.repo.raw, b.id)
            })
        }
    }
}

extension MachineClient {
    public enum CompliancePaths {
        public static let drafts = MachinePath("compliance", "drafts")
        public static func draft(_ id: String, _ action: String) -> MachinePath { drafts.appending(id, action) }
        public static let repos = MachinePath("compliance", "repos")
    }

    public func complianceDrafts() async throws -> [ComplianceDraft] {
        struct Answer: Decodable { let drafts: Lossy<ComplianceDraft> }
        let answer: Answer = try await send("GET", CompliancePaths.drafts)
        return answer.drafts.elements
    }

    /// The repositories a questionnaire may be answered from.
    public func complianceRepos() async throws -> [OpsRepo] {
        struct Answer: Decodable { let repos: [OpsRepo] }
        let answer: Answer = try await send("GET", CompliancePaths.repos)
        return answer.repos
    }

    private struct Tap: Encodable { let hash: String; var text: String? }

    /// Sends the draft as it was read to its targets: may clone and push, so it waits long.
    public func approveCompliance(_ draft: ComplianceDraft) async throws -> ComplianceDraft {
        try await send("POST", CompliancePaths.draft(draft.id, "approve"), body: Tap(hash: draft.hash), wait: Self.writeTimeout)
    }
    /// Keeps the person's text; nothing is sent.
    public func editCompliance(_ draft: ComplianceDraft, text: String) async throws -> ComplianceDraft {
        try await send("POST", CompliancePaths.draft(draft.id, "edit"), body: Tap(hash: draft.hash, text: text), wait: Self.writeTimeout)
    }
    public func ignoreCompliance(_ draft: ComplianceDraft) async throws -> ComplianceDraft {
        try await send("POST", CompliancePaths.draft(draft.id, "ignore"), body: Tap(hash: draft.hash))
    }
    /// A questionnaire answered again from that repository's wiki.
    public func answerCompliance(_ id: String, from repo: OpsRepo) async throws -> ComplianceDraft {
        try await send("POST", CompliancePaths.draft(id, "repo"), body: ["repo": repo.raw], wait: Self.writeTimeout)
    }
}
