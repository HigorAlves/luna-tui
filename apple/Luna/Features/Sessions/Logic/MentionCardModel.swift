import Foundation
import BuddyEngine

/// A mention's card under the message, pure: what the ticket, pull request,
/// Jira issue or thread says now, in the words the board, Git, Jira and the
/// Inbox already use. Tones are the island's state colours (`BotState`),
/// the same for every buddy.
struct MentionCardModel: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case plain, working, waiting, alarm, done }

    /// A pill on the header's right: a stage, a status, checks, a priority word.
    struct Badge: Equatable, Sendable {
        var text: String
        var tone: Tone
    }

    /// One fact on the card's foot, behind its SF Symbol.
    struct Fact: Equatable, Sendable {
        var symbol: String
        var text: String
        var tone: Tone = .plain
    }

    /// What is ticked: criteria, or subtasks when there are none.
    struct Progress: Equatable, Sendable {
        var done: Int
        var total: Int
        var label: String
        var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
    }

    var symbol: String
    /// "LUNA-14 · Ticket · Luna", "luna#29 · Pull request".
    var kicker: String
    /// A ticket's priority, drawn as the board's glyph.
    var priority: BoardPriority? = nil
    var badges: [Badge] = []
    var title: String
    var excerpt: String = ""
    var progress: Progress? = nil
    var facts: [Fact] = []

    nonisolated static let excerptLimit = 220

    // MARK: - Each kind

    nonisolated static func ticket(_ t: BoardTask, board: Board, now: Date) -> MentionCardModel {
        let kicker = ([board.displayId(of: t) ?? "Ticket"] + (board.displayId(of: t) == nil ? [] : ["Ticket"])
                      + [board.project(t.projectId)?.name].compactMap { $0 }).joined(separator: " · ")
        var badges: [Badge] = []
        badges.append(Badge(text: BoardLogic.stage(of: t).name, tone: t.isDone ? .done : .plain))
        if let run = t.runs.last, run.endedAt == nil, let state = run.state {
            switch state {
            case .working: badges.append(Badge(text: "Agent working", tone: .working))
            case .waitingOnYou: badges.append(Badge(text: "Waiting on you", tone: .waiting))
            case .blocked: badges.append(Badge(text: "Blocked", tone: .alarm))
            case .failed: badges.append(Badge(text: "Failed", tone: .alarm))
            case .done, .stopped: break
            }
        }
        let checks = t.acceptance.isEmpty ? t.checklist : t.acceptance
        let progress = checks.isEmpty ? nil
            : Progress(done: checks.filter(\.done).count, total: checks.count, label: t.acceptance.isEmpty ? "subtasks" : "criteria")
        var facts: [Fact] = []
        if let branch = t.branch, !branch.isEmpty { facts.append(Fact(symbol: "arrow.triangle.branch", text: branch)) }
        if let pr = t.pullRequest {
            let tone: Tone = switch pr.checks { case .failing: .alarm; case .running: .working; case .passing: .done; case .none: .plain }
            let checksWord = pr.checks == .none ? pr.state.rawValue : "checks \(pr.checks.rawValue)"
            facts.append(Fact(symbol: "arrow.triangle.pull", text: "PR #\(pr.number) · \(checksWord)", tone: tone))
        }
        if let due = t.dueAt {
            facts.append(Fact(symbol: "calendar", text: "Due " + due.formatted(.iso8601.year().month().day()),
                              tone: !t.isDone && due < now ? .alarm : .plain))
        }
        return MentionCardModel(symbol: MentionSource.task.symbol, kicker: kicker, priority: t.priority, badges: badges,
                                title: t.title, excerpt: excerpt(t.brief), progress: progress, facts: facts)
    }

    nonisolated static func pull(_ p: GitPull) -> MentionCardModel {
        var badges: [Badge] = []
        switch p.checks.state {
        case .failure: badges.append(Badge(text: "Checks failing", tone: .alarm))
        case .pending: badges.append(Badge(text: "Checks running", tone: .working))
        case .success: badges.append(Badge(text: "Checks passing", tone: .done))
        case .none: break
        }
        switch p.pr.review {
        case .approved: badges.append(Badge(text: "Approved", tone: .done))
        case .changesRequested: badges.append(Badge(text: "Changes requested", tone: .waiting))
        case .required, .none: break
        }
        if p.pr.isDraft { badges.append(Badge(text: "Draft", tone: .plain)) }
        var lines = ["\(p.pr.branch) → \(p.pr.base.isEmpty ? "its base" : p.pr.base) · by @\(p.pr.author)"]
        let failed = p.checks.failed.map(\.name)
        if !failed.isEmpty { lines.append("Failing: " + failed.joined(separator: ", ")) }
        var facts: [Fact] = []
        if p.pr.hasConflicts { facts.append(Fact(symbol: "exclamationmark.triangle", text: "Conflicts", tone: .alarm)) }
        if p.pr.unresolvedThreads > 0 {
            facts.append(Fact(symbol: "text.bubble", text: "\(p.pr.unresolvedThreads) open thread\(p.pr.unresolvedThreads == 1 ? "" : "s")", tone: .waiting))
        }
        if p.reviewRequested { facts.append(Fact(symbol: "eye", text: "Your review is asked for", tone: .waiting)) }
        if p.pr.isReadyToMerge(checks: p.checks) { facts.append(Fact(symbol: "checkmark.circle", text: "Ready to merge", tone: .done)) }
        return MentionCardModel(symbol: MentionSource.pull.symbol, kicker: "\(p.pr.shortName) · Pull request", badges: badges,
                                title: p.pr.title, excerpt: lines.joined(separator: " · "), facts: facts)
    }

    nonisolated static func jira(_ i: JiraIssue) -> MentionCardModel {
        var badges: [Badge] = []
        if let status = i.status {
            let tone: Tone = switch i.statusCategory { case .done?: .done; case .indeterminate?: .working; default: .plain }
            badges.append(Badge(text: status, tone: tone))
        }
        if let priority = i.priority { badges.append(Badge(text: priority, tone: .plain)) }
        let criteria = JiraInbox.criteria(i.description)
        var facts: [Fact] = []
        if let due = i.dueAt { facts.append(Fact(symbol: "calendar", text: "Due \(due)")) }
        if !i.labels.isEmpty { facts.append(Fact(symbol: "tag", text: i.labels.joined(separator: ", "))) }
        if !i.comments.isEmpty { facts.append(Fact(symbol: "text.bubble", text: "\(i.comments.count) comment\(i.comments.count == 1 ? "" : "s")")) }
        return MentionCardModel(symbol: MentionSource.jira.symbol, kicker: ([i.key] + [i.issueType].compactMap { $0 }).joined(separator: " · "),
                                badges: badges, title: i.summary, excerpt: excerpt(criteria.body),
                                progress: criteria.checks.isEmpty ? nil
                                    : Progress(done: criteria.checks.filter(\.done).count, total: criteria.checks.count, label: "criteria"),
                                facts: facts)
    }

    /// Another session (`+`): its name, state, folder and last reply.
    nonisolated static func session(_ s: AgentSession) -> MentionCardModel {
        let tone: Tone = switch s.status {
        case .working, .starting: .working
        case .approval, .question: .waiting
        case .failed: .alarm
        default: .plain
        }
        let reply = s.messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text ?? ""
        return MentionCardModel(symbol: MentionSource.session.symbol, kicker: "\(s.kind.displayName) · Session",
                                badges: [Badge(text: s.statusLabel, tone: tone)], title: s.title, excerpt: excerpt(reply),
                                facts: [Fact(symbol: "folder", text: s.cwd.lastPathComponent)])
    }

    nonisolated static func slack(_ i: SlackItem) -> MentionCardModel {
        let place = i.channel.isDirect ? "DM" : "#\(i.channel.name)"
        return thread(symbol: MentionSource.slack.symbol, kicker: "\(place) · Slack", author: i.author.name, text: i.text,
                      priority: i.triage?.priority, waits: i.triage?.expectsReply == true && !i.youReplied && i.doneAt == nil,
                      done: i.doneAt != nil, replies: i.replies, youReplied: i.youReplied)
    }

    nonisolated static func teams(_ i: TeamsItem) -> MentionCardModel {
        thread(symbol: MentionSource.teams.symbol, kicker: "\(i.place.name) · Teams", author: i.author.name, text: i.text,
               priority: i.priority, waits: i.triage?.expectsReply == true && !i.youReplied && i.doneAt == nil,
               done: i.doneAt != nil, replies: i.replies, youReplied: i.youReplied)
    }

    private nonisolated static func thread(symbol: String, kicker: String, author: String, text: String, priority: ChatPriority?,
                                           waits: Bool, done: Bool, replies: Int, youReplied: Bool) -> MentionCardModel {
        var badges: [Badge] = []
        if let priority {
            badges.append(Badge(text: priority.rawValue, tone: priority == .p0 ? .alarm : priority == .p1 ? .waiting : .plain))
        }
        if waits { badges.append(Badge(text: "Needs a reply", tone: .waiting)) }
        if done { badges.append(Badge(text: "Done", tone: .done)) }
        var facts: [Fact] = []
        if replies > 0 { facts.append(Fact(symbol: "arrowshape.turn.up.left", text: "\(replies) repl\(replies == 1 ? "y" : "ies")")) }
        if youReplied { facts.append(Fact(symbol: "checkmark", text: "You replied", tone: .done)) }
        return MentionCardModel(symbol: symbol, kicker: kicker, badges: badges, title: author, excerpt: excerpt(text), facts: facts)
    }

    // MARK: - Words

    /// The first words of a text as one paragraph: markdown's marks left out,
    /// lines joined, cut on a word near `excerptLimit` with an ellipsis.
    nonisolated static func excerpt(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { line -> String in
            var l = line.trimmingCharacters(in: .whitespaces)
            while let first = l.first, "#>*-".contains(first) { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return l
        }.filter { !$0.isEmpty }
        let joined = lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard joined.count > excerptLimit else { return joined }
        let cut = joined.prefix(excerptLimit)
        let end = cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<end]) + "…"
    }
}
