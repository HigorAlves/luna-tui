import Foundation
import LunaMachine

// MARK: - Slack from the machine
// What the machine says of Slack, as Luna's own inbox draws it: its items as
// `SlackItem` (split, reply clock and ticket are the machine's), each
// workspace's state as the tab's, its rules as the settings the rows read.

/// What only the machine knows of an item.
struct SlackMachineFacts: Equatable, Sendable {
    /// The team id; nil on a row from before several workspaces.
    var workspace: String?
    /// Where the machine puts it: no rule of Luna's moves it.
    var split: ChatSplit = .fyi
    var due: Date?
    /// People outside the workspace read it; nil from a machine that doesn't say.
    var external: Bool?
    /// Who is in a group message, "Mika (U1)"; nil from a machine that doesn't say.
    var members: [String]?
    var isVip = false
    /// The thread's kind, and whether the machine asks a person to say it.
    var kind: String?
    var asksKind = false
    /// The ticket made from it, by the machine's id.
    var task: String?
    /// Why an action is off, in the machine's words; one it allows, or doesn't speak of, isn't here.
    var off: [MachineSlackAction.Name: String] = [:]
    /// What to say before an action, when the machine asks for it.
    var confirms: [MachineSlackAction.Name: String] = [:]
    /// What it may be about, and what was said of that.
    var candidates: [MachineSlackItem.Candidate] = []
    var relation: MachineSlackItem.Relation?
    /// The draft waiting for a tap: its words, and what names it.
    var draft: Draft?

    struct Draft: Equatable, Sendable {
        let id: String
        let text: String
        let hash: String
    }
}

/// A reply that may be in Slack already: nobody heard whether it went. It is never sent again by itself;
/// a press can, once the thread was read from Slack since. Memory only.
struct UnsettledReply: Equatable, Sendable {
    let id = UUID()
    let words: String
    /// The machine's words, or why there were none.
    let why: String
    let since: Date
    /// Its key is spent there: another press is another reply. Else the machine may not have had it, and
    /// the same key posts it once whichever it was.
    let isSpent: Bool
    /// The thread was read from Slack since.
    var checked = false
    /// A message of yours with those words is in it.
    var isThere = false
}

/// What `SlackInbox` asks of the machine, each from the user's click or a view's read.
@MainActor
protocol SlackMachineActions: AnyObject {
    func refresh() async throws
    func thread(_ id: String) async throws -> MachineSlackThread
    func reply(_ id: String, text: String, nudge: Bool, draft: (id: String, hash: String)?, key: String) async throws
    func setDone(_ id: String, _ done: Bool) async throws
    func undo(_ id: String) async throws
    func snooze(_ id: String, until: Date?) async throws
    func setPriority(_ id: String, _ priority: MachineSlackPriority) async throws
    func setKind(_ id: String, _ kind: String) async throws
    func relate(_ id: String, _ relation: MachineSlackItem.Relation.Kind, target: String?) async throws
    /// The ticket's id, as the board has it.
    func makeTicket(_ id: String, title: String, key: String) async throws -> String
    func addWatch(workspace: String, kind: MachineSlackWatch.Kind, value: String, label: String, floor: MachineSlackPriority?, key: String) async throws
    func changeWatch(_ id: String, enabled: Bool?, floor: MachineSlackPriority??) async throws
    func removeWatch(_ id: String) async throws
    func usergroups(_ workspace: String) async throws -> [MachineSlackUsergroup]
    func channels(_ workspace: String) async throws -> [MachineSlackChannel]
}

/// Why a thing asked of the machine didn't go, in its words.
enum SlackError: Error, Equatable, Sendable, LocalizedError {
    case failed(String)

    var errorDescription: String? { if case .failed(let why) = self { why } else { nil } }
}

/// Live updates, as the machine says its workspaces have them.
enum SlackSocketState: String, Equatable, Sendable {
    case off, connected, disconnected
}

enum SlackMachine {
    nonisolated static func item(_ m: MachineSlackItem, vips: [String] = []) -> SlackItem {
        let author = SlackAuthor(m.author)
        var item = SlackItem(id: m.id, kind: kind(m.kind), channel: SlackChannel(m.channel), author: author, text: m.text, ts: SlackTs.ts(m.ts),
                             threadTs: m.threadTs, count: m.count, replies: m.replies, matched: m.matched,
                             context: m.context.map { SlackMessage(ts: $0.ts, author: SlackAuthor($0.user), text: $0.text) },
                             permalink: m.permalink, youReplied: m.youReplied, arrivedAt: m.ts, doneAt: m.doneAt, snoozedUntil: m.snoozedUntil,
                             reopenedAt: m.reopenedAt, linkedTicket: m.task.flatMap(UUID.init(uuidString:)))
        item.triage = m.triage.flatMap { t in
            guard let priority = ChatPriority(t.priority) else { return nil }
            return ChatTriage(priority: priority, category: category(t.category), expectsReply: t.expectsReply, summary: t.summary, why: t.why,
                               by: t.overridden ? .you : t.by == .rules ? .rules : .model, draft: m.draft?.text ?? t.draft, overridden: t.overridden)
        }
        item.machine = SlackMachineFacts(workspace: m.workspace, split: split(m.split), due: m.dueAt, external: m.channel.external, members: m.channel.members, isVip: m.vip ?? isVip(author, vips),
                                         kind: m.kindOfThread, asksKind: m.asksKind, task: m.task,
                                         off: Dictionary(m.actions.filter { !$0.allowed }.map { ($0.id, $0.reason ?? "not now") }) { $1 },
                                         confirms: Dictionary(m.actions.compactMap { a in a.confirm.map { (a.id, $0) } }) { $1 },
                                         candidates: m.candidates, relation: m.relation,
                                         draft: m.draft.flatMap { d in d.hash.map { .init(id: d.id, text: d.text, hash: $0) } })
        return item
    }

    /// One split this build has no name for is something for your information: shown, never hidden.
    nonisolated static func split(_ s: MachineSlackItem.Split) -> ChatSplit {
        switch s {
        case .needsReply: .needsReply
        case .waitingOnThem: .waitingOnOthers
        case .decide: .decide
        case .fyi, .unknown: .fyi
        case .snoozed: .snoozed
        case .done: .done
        }
    }

    nonisolated static func kind(_ k: MachineSlackItem.Kind) -> SlackItemKind {
        switch k {
        case .mention, .threadReply, .unknown: .mention
        case .dm: .dm
        case .reaction: .reaction
        case .watch: .watch
        case .automated: .automated
        }
    }

    nonisolated static func category(_ c: MachineSlackItem.Triage.Category) -> ChatCategory {
        switch c {
        case .blocker: .blocker
        case .decision: .decision
        case .question: .question
        case .request, .complianceRequest: .request
        case .fyi, .unknown: .fyi
        case .social: .social
        case .automated: .automated
        }
    }

    /// A message with its formatting, from the pieces the machine cut it in: never read as Markdown, so no
    /// word of it can become a link. Nil when it gave none.
    nonisolated static func attributed(_ runs: [MachineSlackRun]) -> AttributedString? {
        guard !runs.isEmpty else { return nil }
        var out = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            for style in run.style {
                switch style {
                case .bold: intent.insert(.stronglyEmphasized)
                case .italic, .quote: intent.insert(.emphasized)
                case .strike: intent.insert(.strikethrough)
                case .code, .pre: intent.insert(.code)
                case .unknown: break
                }
            }
            if run.isMention { intent.insert(.stronglyEmphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            if let link = run.link { piece.link = link }
            out += piece
        }
        return out
    }

    /// What a person may say a thread is, in the machine's words.
    nonisolated static let kinds: [(id: String, label: String)] = [
        ("incident", "Incident"), ("bug", "Bug"), ("request", "Request"), ("question", "Question"), ("fyi", "For your information"),
        ("chatter", "Chatter"), ("compliance_request", "Compliance request"),
    ]
    nonisolated static func kindLabel(_ id: String) -> String { kinds.first { $0.id == id }?.label ?? id }

    /// The machine's VIPs are names, handles or ids, as a person wrote them.
    nonisolated static func isVip(_ author: SlackAuthor, _ vips: [String]) -> Bool {
        func plain(_ s: String) -> String { (s.hasPrefix("@") ? String(s.dropFirst()) : s).lowercased() }
        return !author.isBot && vips.contains { $0 == author.id || plain($0) == plain(author.name) }
    }

    // MARK: The connection

    /// What the tab says of it. `on` nil: the machine's settings weren't read yet.
    nonisolated static func state(_ snapshot: MachineSlackSnapshot?, problem: String?, on: Bool?) -> SlackInbox.State {
        if let problem { return .failed(problem) }
        if on == false { return .failed("Slack is turned off on the Harness: turn it on in Settings → Chat → Slack.") }
        guard let snapshot else { return .checking }
        guard !snapshot.workspaces.isEmpty else { return .failed("The Harness has no Slack workspace: add one in Settings → Chat → Slack.") }
        let failed = snapshot.workspaces.compactMap { w in w.error.map { (w.name ?? "A workspace", $0) } }
        guard failed.count == snapshot.workspaces.count else { return .connected }
        return .failed(failed.count == 1 ? failed[0].1 : failed.map { "\($0): \($1)" }.joined(separator: "; "))
    }

    nonisolated static func socket(_ snapshot: MachineSlackSnapshot?) -> SlackSocketState {
        let all = (snapshot?.workspaces ?? []).map(\.socket).filter { $0 == .connected || $0 == .disconnected }
        return all.isEmpty ? .off : all.contains(.disconnected) ? .disconnected : .connected
    }

    /// The oldest of the workspaces' last reads: nothing shown is older.
    nonisolated static func lastRead(_ snapshot: MachineSlackSnapshot?) -> Date? { snapshot?.workspaces.compactMap(\.polledAt).min() }

    /// The rows' rules, as the machine's.
    nonisolated static func settings(_ values: MachineSlackValues?, _ snapshot: MachineSlackSnapshot?) -> SlackSettings {
        var s = SlackSettings()
        s.quietHours = nil
        let ready = snapshot?.workspaces.filter { $0.team != nil } ?? []
        // One workspace: the foot names it. Several: none alone.
        if ready.count == 1, let w = ready.first { s.account = SlackAccount(userId: w.me?.id ?? "", name: w.me?.name ?? "", team: w.name ?? "", url: "") }
        guard let values else { return s }
        s.quietHours = values.quietHours.map { ChatQuietHours(start: $0.start, end: $0.end) }
        s.markRead = values.markRead
        s.readEveryMinutes = max(1, values.intervalSeconds / 60)
        return s
    }
}

extension ChatPriority {
    init?(_ p: MachineSlackPriority) { self.init(rawValue: p.rawValue) }
    var wire: MachineSlackPriority { MachineSlackPriority(rawValue: rawValue) ?? .unknown }
}

extension SlackAuthor {
    init(_ u: MachineSlackUser) { self.init(id: u.id, name: u.name, isBot: u.isBot) }
}

extension SlackChannel {
    init(_ p: MachineSlackPlace) {
        let kind: Kind = switch p.kind {
        case .channel, .unknown: .channel
        case .group: .group
        case .dm: .dm
        case .mpim: .mpim
        }
        self.init(id: p.id, name: p.name, kind: kind)
    }
}
