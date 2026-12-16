import Foundation

/// What an `@` mention in a session's composer stands for.
enum MentionRef: Hashable, Codable, Sendable {
    /// A board ticket, by its id.
    case task(UUID)
    /// A pull request from the GitHub poll, by `GitHubPullRequest.id` ("owner/repo#12").
    case pull(String)
    /// A Jira issue, by its key.
    case jira(String)
    /// A Slack inbox item, by `SlackItem.id`.
    case slack(String)
    /// A Teams inbox item, by `TeamsItem.id`.
    case teams(String)
    /// Another session Luna runs, by its id (`+` in the composer; Labs: Session tools).
    case session(UUID)

    var source: MentionSource {
        switch self {
        case .task: .task
        case .pull: .pull
        case .jira: .jira
        case .slack: .slack
        case .teams: .teams
        case .session: .session
        }
    }
}

enum MentionSource: Int, CaseIterable, Sendable {
    case task, pull, jira, slack, teams, session

    /// Its SF Symbol: the list's rows and the thread's cards.
    var symbol: String {
        switch self {
        case .task: "rectangle.stack"
        case .pull: "arrow.triangle.pull"
        case .jira: "ticket"
        case .slack: "number"
        case .teams: "bubble.left.and.bubble.right"
        case .session: "bubble.left.and.text.bubble.right"
        }
    }

    /// How a card names it when its source no longer holds it.
    var label: String {
        switch self {
        case .task: "Ticket"
        case .pull: "Pull request"
        case .jira: "Jira issue"
        case .slack: "Slack thread"
        case .teams: "Teams thread"
        case .session: "Session"
        }
    }

    /// How the block names it to the agent.
    var kind: String {
        switch self {
        case .task: "board ticket"
        case .pull: "pull request"
        case .jira: "Jira issue"
        case .slack: "Slack thread"
        case .teams: "Teams thread"
        case .session: "session"
        }
    }
}

/// A pick kept beside the draft: the token typed into the text and what it
/// stands for, so a board prefix that is also a Jira project's key is never
/// guessed at.
struct SessionMention: Hashable, Codable, Sendable {
    var token: String
    var ref: MentionRef
}

/// A row the `@` list offers.
struct MentionCandidate: Equatable, Sendable, Identifiable {
    /// Without the `@`.
    var token: String
    var title: String
    var detail: String
    /// An SF Symbol.
    var symbol: String
    var ref: MentionRef
    var id: String { token }
    var source: MentionSource { ref.source }
}

/// The words of a message, its mentions' tokens apart: the bubble tints them.
enum MentionSegment: Equatable, Sendable {
    case text(String)
    case mention(SessionMention)
}

/// One mention as the agent reads it.
struct MentionEntry: Equatable, Sendable {
    var token: String
    var kind: String
    var body: String
    /// Whose words it is made of, when others wrote it: set apart as untrusted, after the cut.
    var untrusted: String? = nil
}

/// Which rows the query's shape puts first.
enum MentionLead: Equatable, Sendable {
    /// Digits or `#12`: the repository's issues and pull requests.
    case refs
    /// `LUNA-14`, `luna#10`, `slack:…`: tickets, pull requests and threads by token.
    case keys
    /// Words: the project's files.
    case files
}

/// `@` mentions in a session's composer, pure: the tokens, which picks are
/// still in the text, the list's order, and what each one is for the agent.
/// The text the agent reads is written when the message is sent, from what
/// Luna holds then (`MentionSources`), and goes as the message's context: the
/// thread shows only the words.
enum SessionMentions {
    nonisolated static let heading = "Mentioned in this message (the user picked these; Luna wrote what each one is):"

    /// Rows a source shows at most; an empty `@` shows fewer.
    nonisolated static let perSource = 5
    nonisolated static let perSourceEmpty = 3

    /// About how many tokens one mention may take: Apple's runner cuts a
    /// message to 30 % of a small context, so its share is smaller.
    nonisolated static func itemTokens(kind: AgentKind) -> Int { kind == .apple ? 500 : 1500 }

    // MARK: - Tokens

    /// "LUNA-14"; a ticket with no project, its title quoted.
    nonisolated static func token(task: BoardTask, board: Board) -> String {
        board.displayId(of: task) ?? FileMentions.inserted(task.title.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated static func token(slack item: SlackItem) -> String { "slack:" + slug(item.channel.name) }
    nonisolated static func token(teams item: TeamsItem) -> String { "teams:" + slug(item.place.name) }

    /// "platform-incidents" from "Platform › incidents": letters and digits, a dash between.
    nonisolated static func slug(_ name: String) -> String {
        var out = "", dash = false
        for ch in name.lowercased() {
            if ch.isLetter || ch.isNumber {
                if dash && !out.isEmpty { out.append("-") }
                out.append(ch); dash = false
            } else { dash = true }
        }
        return out.isEmpty ? "thread" : out
    }

    /// A token met before gets "-2", "-3": every row's token is its own.
    nonisolated static func unique(_ candidates: [MentionCandidate]) -> [MentionCandidate] {
        var taken = Set<String>()
        return candidates.map { c in
            var c = c
            var n = 1, token = c.token
            while taken.contains(token) { n += 1; token = "\(c.token)-\(n)" }
            taken.insert(token)
            c.token = token
            return c
        }
    }

    /// `@token` is in the text as a whole token: an `@` before it, and no
    /// token character after it.
    nonisolated static func contains(_ token: String, in text: String) -> Bool {
        let needle = written(token)
        var from = text.startIndex
        while let r = text.range(of: needle, range: from..<text.endIndex) {
            let startOK = r.lowerBound == text.startIndex || !isTokenCharacter(text[text.index(before: r.lowerBound)])
            if startOK && endsToken(text, at: r.upperBound) { return true }
            from = r.upperBound
        }
        return false
    }

    /// How a token stands in the words: `@LUNA-14`, or a session's `+name` as it is.
    nonisolated static func written(_ token: String) -> String { token.hasPrefix("+") ? token : "@" + token }

    private nonisolated static func isTokenCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || "-_#:/".contains(c)
    }

    /// A token ends here: the text ends, or what follows can't go on a token
    /// (punctuation that ends a sentence, like "@LUNA-14:" or "@luna#29/", is not).
    private nonisolated static func endsToken<S: StringProtocol>(_ text: S, at i: S.Index) -> Bool {
        guard i < text.endIndex else { return true }
        let c = text[i]
        guard isTokenCharacter(c) else { return true }
        guard !(c.isLetter || c.isNumber) else { return false }
        let next = text.index(after: i)
        return next == text.endIndex || !(text[next].isLetter || text[next].isNumber)
    }

    /// The picks whose token is still in the text, each thing once.
    nonisolated static func kept(_ picked: [SessionMention], in text: String) -> [SessionMention] {
        var seen = Set<MentionRef>()
        return picked.filter { contains($0.token, in: text) && seen.insert($0.ref).inserted }
    }

    /// `@LUNA-14`, `@PLAT-412` typed by hand: a key after an `@` that starts a word.
    nonisolated static func typedKeys(in text: String) -> [String] {
        var seen = Set<String>()
        return text.matches(of: #/(?:^|[\s(\[{])@([A-Z][A-Z0-9_]*-\d+)\b/#)
            .map { String($0.output.1) }
            .filter { seen.insert($0).inserted }
    }

    /// A typed key stands for something only when one source knows it.
    nonisolated static func resolveTyped(_ key: String, task: UUID?, jiraKnows: Bool) -> MentionRef? {
        switch (task, jiraKnows) {
        case (let id?, false): .task(id)
        case (nil, true): .jira(key)
        default: nil
        }
    }

    /// The words cut around each mention's token (`@token`, whole), in order.
    nonisolated static func segments(_ text: String, mentions: [SessionMention]) -> [MentionSegment] {
        var out: [MentionSegment] = []
        var rest = Substring(text)
        func flush(_ s: Substring) { if !s.isEmpty { out.append(.text(String(s))) } }
        while !rest.isEmpty {
            // The earliest whole token among the mentions.
            var best: (range: Range<Substring.Index>, mention: SessionMention)?
            for m in mentions {
                var from = rest.startIndex
                while let r = rest.range(of: written(m.token), range: from..<rest.endIndex) {
                    let startOK = r.lowerBound == rest.startIndex || !isTokenCharacter(rest[rest.index(before: r.lowerBound)])
                    if startOK && endsToken(rest, at: r.upperBound) {
                        if best == nil || r.lowerBound < best!.range.lowerBound { best = (r, m) }
                        break
                    }
                    from = r.upperBound
                }
            }
            guard let best else { flush(rest); break }
            flush(rest[..<best.range.lowerBound])
            out.append(.mention(best.mention))
            rest = rest[best.range.upperBound...]
        }
        return out
    }

    /// The words without `@token` (each whole one), and the space after it.
    nonisolated static func removing(_ token: String, from text: String) -> String {
        let m = SessionMention(token: token, ref: .jira(""))
        var out = ""
        var dropSpace = false
        for part in segments(text, mentions: [m]) {
            switch part {
            case .text(let s): out += dropSpace && s.hasPrefix(" ") ? String(s.dropFirst()) : s; dropSpace = false
            case .mention: dropSpace = true
            }
        }
        return out
    }

    /// A prompt without the block a terminal's carries after its words.
    nonisolated static func words(_ text: String) -> String {
        guard let r = text.range(of: "\n\n" + heading) else { return text }
        return String(text[..<r.lowerBound])
    }

    /// "owner/repo#29" as its page on GitHub.
    nonisolated static func pullURL(_ id: String) -> URL? {
        let parts = id.split(separator: "#")
        guard parts.count == 2, parts[0].split(separator: "/").count == 2, Int(parts[1]) != nil else { return nil }
        return URL(string: "https://github.com/\(parts[0])/pull/\(parts[1])")
    }

    // MARK: - The list

    nonisolated static func lead(_ query: String) -> MentionLead {
        if query.hasPrefix("#") || (!query.isEmpty && query.allSatisfy(\.isNumber)) { return .refs }
        if query.contains("#") || query.hasPrefix("slack:") || query.hasPrefix("teams:")
            || query.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]*-\d*/#) != nil { return .keys }
        return .files
    }

    /// Sources in the order the query puts them.
    nonisolated static func order(_ lead: MentionLead) -> [MentionSource] {
        switch lead {
        case .refs: [.pull, .task, .jira, .slack, .teams]
        case .keys: [.task, .jira, .pull, .slack, .teams]
        case .files: [.task, .pull, .jira, .slack, .teams]
        }
    }

    /// Token prefix › token inside › title inside (two letters or more);
    /// candidates keep the order they came in within a tier; five a source.
    nonisolated static func rank(_ candidates: [MentionCandidate], query: String) -> [MentionCandidate] {
        let q = (query.hasPrefix("#") ? String(query.dropFirst()) : query).lowercased()
        let cap = q.isEmpty ? perSourceEmpty : perSource
        func tier(_ c: MentionCandidate) -> Int? {
            if q.isEmpty { return 0 }
            let t = c.token.lowercased()
            if t.hasPrefix(q) || t.hasPrefix("\"" + q) { return 0 }
            if t.contains(q) { return 1 }
            if q.count >= 2, c.title.lowercased().contains(q) { return 2 }
            return nil
        }
        return order(lead(query)).flatMap { source in
            candidates.enumerated()
                .compactMap { i, c in c.source == source ? tier(c).map { (tier: $0, i: i, c: c) } : nil }
                .sorted { ($0.tier, $0.i) < ($1.tier, $1.i) }
                .prefix(cap).map(\.c)
        }
    }

    /// The whole `@` list: what is attached first, then by the query's shape.
    /// Words keep the files that start with them ahead of everything else;
    /// an empty `@` leads with the mentions (the session's own ticket first).
    nonisolated static func arrange<T>(attached: [T], files: [T], strongFiles: Int, github: [T], mentions: [T],
                                       lead: MentionLead, query: String) -> [T] {
        switch lead {
        case .refs: return attached + github + mentions + files
        case .keys: return attached + mentions + github + files
        case .files:
            if query.isEmpty { return attached + mentions + github + files }
            let strong = min(strongFiles, files.count)
            return attached + Array(files.prefix(strong)) + mentions + github + Array(files.dropFirst(strong))
        }
    }

    // MARK: - Rows

    nonisolated static func candidate(task: BoardTask, board: Board) -> MentionCandidate {
        let stage: String? = BoardLogic.stage(of: task).name
        let project = board.project(task.projectId)?.name
        return MentionCandidate(token: token(task: task, board: board), title: task.title,
                                detail: (["Ticket"] + [stage, project].compactMap { $0 }).joined(separator: " · "),
                                symbol: MentionSource.task.symbol, ref: .task(task.id))
    }

    nonisolated static func candidate(pull p: GitPull) -> MentionCandidate {
        let checks: String? = switch p.checks.state {
        case .failure: "checks failing"
        case .pending: "checks running"
        case .success: "checks passing"
        case .none: nil
        }
        return MentionCandidate(token: p.pr.shortName, title: p.pr.title,
                                detail: (["Pull request", p.repoName] + [p.pr.isDraft ? "draft" : nil, checks].compactMap { $0 }).joined(separator: " · "),
                                symbol: MentionSource.pull.symbol, ref: .pull(p.pr.id))
    }

    /// `site`: its tag, where two sites meet.
    nonisolated static func candidate(jira i: JiraIssue, site: String? = nil) -> MentionCandidate {
        MentionCandidate(token: i.key, title: i.summary,
                         detail: (["Jira"] + [site, i.status].compactMap { $0 }).joined(separator: " · "),
                         symbol: MentionSource.jira.symbol, ref: .jira(i.id))
    }

    nonisolated static func candidate(slack i: SlackItem) -> MentionCandidate {
        let place = i.channel.isDirect ? "DM with \(i.channel.name)" : "#\(i.channel.name)"
        return MentionCandidate(token: token(slack: i), title: firstLine(i.triage?.summary, else: i.text),
                                detail: "Slack · \(place) · \(i.author.name)", symbol: MentionSource.slack.symbol, ref: .slack(i.id))
    }

    nonisolated static func candidate(teams i: TeamsItem) -> MentionCandidate {
        MentionCandidate(token: token(teams: i), title: firstLine(i.triage?.summary, else: i.text),
                         detail: "Teams · \(i.place.name) · \(i.author.name)", symbol: MentionSource.teams.symbol, ref: .teams(i.id))
    }

    private nonisolated static func firstLine(_ summary: String?, else text: String) -> String {
        let s = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ChatItems.firstLine(s.isEmpty ? text : s)
    }

    // MARK: - What the agent reads

    nonisolated static func context(task: BoardTask, board: Board) -> String {
        var lines = ["Ticket \(board.displayId(of: task).map { $0 + " " } ?? "")on Luna's board"]
        var meta: [String] = []
        meta.append("Stage: \(BoardLogic.stage(of: task).name)")
        if task.priority != .none { meta.append("Priority: \(task.priority.label)") }
        if let project = board.project(task.projectId)?.name { meta.append("Project: \(project)") }
        if task.isDone { meta.append("Done") }
        if !meta.isEmpty { lines.append(meta.joined(separator: " · ")) }
        if !task.labels.isEmpty { lines.append("Labels: " + task.labels.joined(separator: ", ")) }
        if let due = task.dueAt { lines.append("Due: " + due.formatted(.iso8601.year().month().day())) }
        if let branch = task.branch, !branch.isEmpty { lines.append("Branch: \(branch)") }
        if let pr = task.pullRequest {
            lines.append("Pull request: #\(pr.number) (\(pr.state.rawValue), checks \(pr.checks.rawValue)) \(pr.url.absoluteString)")
        }
        if let link = task.jira { lines.append("Jira: \(link.key) \(link.url)") }
        // What the Luna machine says of it, while it keeps the board.
        if let facts = task.machine {
            lines.append("On the Harness: \(facts.words) · id \(facts.ticketId)")
            if let question = facts.question { lines.append("Its gate asks: \(question)") }
            if let reason = facts.reason { lines.append("It stopped: \(reason)") }
            if let holder = facts.session { lines.append("Held by a \(holder.agent) session") }
        }
        return lines.joined(separator: "\n") + "\n\n" + BoardLogic.briefPrompt(for: task)
    }

    nonisolated static func context(pull p: GitPull) -> String {
        var lines = [GitAgentJob.header(p), "Title: \(p.pr.title)"]
        var who = "By @\(p.pr.author)"
        if p.pr.isDraft { who += " · draft" }
        if p.mine { who += " · the user's own" }
        if p.reviewRequested { who += " · the user's review is asked for" }
        lines.append(who)
        switch p.checks.state {
        case .failure:
            let names = p.checks.failed.map(\.name)
            lines.append("Checks: failing" + (names.isEmpty ? "" : " (\(names.joined(separator: ", ")))"))
        case .pending: lines.append("Checks: running")
        case .success: lines.append("Checks: passing")
        case .none: lines.append("Checks: none")
        }
        switch p.pr.review {
        case .approved: lines.append("Review: approved")
        case .changesRequested: lines.append("Review: changes requested")
        case .required: lines.append("Review: required")
        case .none: break
        }
        if p.pr.hasConflicts { lines.append("Conflicts with its base") }
        if p.pr.unresolvedThreads > 0 { lines.append("Unresolved review threads: \(p.pr.unresolvedThreads)") }
        return lines.joined(separator: "\n")
    }

    /// The issue's fields, its description (half the budget at most), then
    /// the latest comments that fit, oldest first.
    nonisolated static func context(jira i: JiraIssue, tokens: Int) -> String {
        var head = ["Jira issue \(i.key): \(i.summary)", i.url]
        let fields = [i.status.map { "Status: \($0)" }, i.issueType.map { "Type: \($0)" }, i.priority.map { "Priority: \($0)" },
                      i.dueAt.map { "Due: \($0)" }].compactMap { $0 }
        if !fields.isEmpty { head.append(fields.joined(separator: " · ")) }
        if !i.labels.isEmpty { head.append("Labels: " + i.labels.joined(separator: ", ")) }
        var text = head.joined(separator: "\n")
        let description = i.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty { text += "\n\nDescription:\n" + JiraCommentDigest.cut(description, tokens: max(100, tokens / 2)) }
        guard !i.comments.isEmpty else { return text }
        var budget = tokens - ContextBudget.estimate(text)
        var kept: [String] = []
        for c in i.comments.reversed() {
            let when = JiraInbox.commentDate(c.created).map { " (\($0.formatted(.iso8601.year().month().day())))" } ?? ""
            var block = "\(c.author)\(when):\n\(c.text.trimmingCharacters(in: .whitespacesAndNewlines))"
            let cost = ContextBudget.estimate(block) + 2
            if cost > budget {
                // The latest always goes, cut; an earlier one that doesn't fit ends the list.
                guard kept.isEmpty, budget > 50 else { break }
                block = JiraCommentDigest.cut(block, tokens: budget - 2)
            }
            kept.append(block)
            budget -= ContextBudget.estimate(block) + 2
            if budget <= 0 { break }
        }
        text += "\n\nComments, oldest first:"
        if kept.count < i.comments.count { text += "\n[Earlier comments are left out: too long to read here.]" }
        return text + "\n\n" + kept.reversed().joined(separator: "\n\n")
    }

    nonisolated static func context(slack i: SlackItem) -> String { SlackItems.quoted(i) }
    nonisolated static func context(teams i: TeamsItem) -> String { TeamsItems.ticketDraft(i).description }

    /// What goes after the message's words: each mention under its token, cut to `tokens`.
    nonisolated static func block(_ entries: [MentionEntry], tokens: Int) -> String {
        guard !entries.isEmpty else { return "" }
        let items = entries.map { e in
            let body = JiraCommentDigest.cut(e.body, tokens: tokens)
            return "@\(e.token) · \(e.kind)\n" + (e.untrusted.map { SessionToolText.untrusted($0, body) } ?? body)
        }
        return "\n\n" + heading + "\n\n" + items.joined(separator: "\n\n")
    }
}

// MARK: - `+` a session, `#M` a message (Labs: Session tools)

extension SessionMentions {
    /// `+` lists every other session: waiting on you first, then the most recently active.
    nonisolated static func sessionCandidates(_ sessions: [AgentSession], excluding current: UUID?, query: String,
                                              now: Date = Date()) -> [MentionCandidate] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let waiting: (AgentSession) -> Bool = { $0.status == .approval || $0.status == .question }
        let shown = sessions.filter { $0.id != current && (q.isEmpty || $0.title.lowercased().contains(q) || slug($0.title).contains(q)) }
            .sorted { a, b in
                if waiting(a) != waiting(b) { return waiting(a) }
                return a.lastActivity > b.lastActivity
            }
        return unique(shown.map { s in
            let detail = waiting(s) ? s.statusLabel : "\(s.cwd.lastPathComponent) · \(ago(s.lastActivity, now: now))"
            return MentionCandidate(token: "+" + slug(s.title), title: s.title, detail: detail, symbol: MentionSource.session.symbol, ref: .session(s.id))
        })
    }

    /// "now", "12m", "2h", "3d".
    nonisolated static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }

    /// What a `+` session says to the agent: its name and engine, its last reply, the files it changed.
    nonisolated static func context(session s: AgentSession) -> String {
        var text = "Session \u{201C}\(s.title)\u{201D} (\(s.kind.displayName), in \(s.cwd.path))"
        if let reply = s.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty }) {
            text += "\nLast reply:\n" + reply.text
        } else {
            text += "\nNo reply yet."
        }
        var seen = Set<String>()
        let files = s.messages.compactMap { $0.tool }.filter { $0.kind == .edit && !$0.detail.isEmpty }.map(\.detail)
            .filter { seen.insert($0).inserted }
        if !files.isEmpty { text += "\n\nFiles changed: " + files.joined(separator: ", ") }
        return text
    }

    /// The numbers `#M3` names in the words, each once, in order.
    nonisolated static func messageReferences(in text: String) -> [Int] {
        var seen = Set<Int>()
        return text.matches(of: #/#M(\d+)\b/#).compactMap { Int($0.output.1) }.filter { $0 > 0 && seen.insert($0).inserted }
    }

    /// What each `#M` names, for the agent: that prompt's words, cut to the budget; a number with no prompt says nothing.
    nonisolated static func context(references: [Int], messages: [AgentMessage], tokens: Int) -> String {
        let numbers = MessageNumbers.numbers(messages)
        let byNumber = Dictionary(numbers.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let lines = references.compactMap { n -> String? in
            guard let id = byNumber[n], let m = messages.first(where: { $0.id == id }) else { return nil }
            return "\(MessageNumbers.label(n)): " + JiraCommentDigest.cut(m.text, tokens: tokens)
        }
        guard !lines.isEmpty else { return "" }
        return "\n\nEarlier messages of the user's in this session, named by number:\n" + lines.joined(separator: "\n")
    }
}
