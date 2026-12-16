import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The notch's Inbox as one queue (docs/design/island/island-redesign.html,
/// "Inbox"; NotchInbox and NotchDecisions 5, 9, 10): what blocks an agent
/// first, then the board's, the pull requests and the P0 messages, each
/// oldest first; `NeedsYou` counts exactly that queue; the words, buttons and
/// keys are the board's; a visit keeps what was answered green and its place.
struct InboxQueueTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ s: TimeInterval) -> Date { now.addingTimeInterval(-s) }

    private func pr(_ n: Int, checks: GitHubPullRequest.Checks = .passing, author: String = "mkato", hoursAgo: Double = 72) -> GitHubPullRequest {
        var p = GitHubPullRequest(repository: "acme/pandacode", number: n, title: "PR \(n)",
                                  url: URL(string: "https://github.com/acme/pandacode/pull/\(n)")!, author: author, branch: "b\(n)",
                                  isDraft: false, updatedAt: ago(hoursAgo * 3600), checks: checks, review: .none, hasConflicts: false)
        p.createdAt = ago(hoursAgo * 3600)
        return p
    }

    private func sources() -> InboxQueue.Sources {
        var s = InboxQueue.Sources(now: now)
        s.approvals = [ApprovalInfo(sessionId: "codex-1", tool: "Bash", command: "xcodebuild test", since: ago(40),
                                    reason: "Run the suite to check the Usage fix.")]
        var q = PendingQuestion(sessionId: "claude-2", items: [.init(header: "Cards", question: "Which stale cards?", options: ["A", "B", "C"], multiSelect: true),
                                                               .init(header: "When", question: "When?", options: ["Now"])])
        q.answerable = true
        q.since = ago(90)
        s.questions = [q]
        let task = UUID()
        s.board = [Inbox.Item(kind: .waiting, taskId: task, since: ago(3000), ticket: "LUNA-48", text: "waits on you: Board: fixed stages"),
                   Inbox.Item(kind: .approval, taskId: UUID(), since: ago(10), ticket: "LUNA-45", text: "held")]
        s.tickets[task] = InboxQueue.Ticket(display: "LUNA-48", title: "Board: fixed stages", project: "luna-notch", stage: "Triage",
                                            criteria: [BoardCheck(text: "Eight stages"), BoardCheck(text: "Approve is a click", done: true)],
                                            estimateMinutes: 180, canStart: true)
        s.reviews = [pr(212)]
        s.messages = [InboxQueue.Message(source: .slack, itemId: "C1:1", author: "Mika", place: "#incidents",
                                         text: "beta.14 crashes on wake", since: ago(720))]
        s.askers["codex-1"] = InboxQueue.Asker(who: "Codex in the assistant", project: "luna-notch")
        return s
    }

    // MARK: - The order

    @Test func whatBlocksAnAgentComesFirstThenEachGroupOldestFirst() {
        let es = InboxQueue.entries(sources())
        #expect(es.map(\.kind) == [.question, .approval, .waiting, .review, .message],
                "the question is older than the approval; the board's held request is the queue's own")
        #expect(InboxQueue.firstBlocking(es)?.kind == .question)
    }

    @Test func theHeaderCountsExactlyTheQueue() {
        let es = InboxQueue.entries(sources())
        let n = NeedsYou(entries: es)
        #expect(n.count == es.count)
        #expect(n.approvals == 1 && n.questions == 1 && n.board == 1 && n.reviews == 1 && n.p0Messages == 1)
        #expect(n.blocksAnAgent)
    }

    @Test func aSnoozeAndAnAgentAtWorkLeaveTheQueueAndTheCount() {
        var s = sources()
        s.snoozed["review-\(pr(212).id)"] = now.addingTimeInterval(60)
        #expect(!InboxQueue.entries(s).contains { $0.kind == .review })
        s.snoozed["review-\(pr(212).id)"] = now.addingTimeInterval(-1)
        #expect(InboxQueue.entries(s).contains { $0.kind == .review }, "a snooze that ended shows it again")
        s.agentAtWork = [pr(212).id]
        let es = InboxQueue.entries(s)
        #expect(!es.contains { $0.kind == .review })
        #expect(NeedsYou(entries: es).reviews == 0)
    }

    // MARK: - Words

    @Test func theCardsWordsAreTheBoards() {
        let es = InboxQueue.entries(sources())
        let approval = es.first { $0.kind == .approval }!
        #expect(InboxQueue.label(approval) == "ALLOW?")
        #expect(InboxQueue.meta(approval, now: now) == "Codex in the assistant · luna-notch · 40 s ago")
        #expect(InboxQueue.title(approval) == "Wants to run a command")
        let question = es.first { $0.kind == .question }!
        #expect(InboxQueue.label(question) == "QUESTION · 1 of 2")
        let plan = es.first { $0.kind == .waiting }!
        #expect(InboxQueue.meta(plan, now: now) == "LUNA-48 · luna-notch · Triage")
        #expect(InboxQueue.title(plan) == "Board: fixed stages")
        #expect(InboxQueue.criteriaLine(plan.ticket!) == "○ Eight stages · ✓ Approve is a click")
        #expect(InboxQueue.planNumbers(plan.ticket!).map(\.value) == ["2", "3 h", "0", "no"])
        let review = es.first { $0.kind == .review }!
        #expect(InboxQueue.meta(review, now: now) == "pandacode #212 · mkato · 3 d")
        #expect(InboxQueue.age(ago(40), now: now) == "40 s")
        #expect(InboxQueue.age(ago(720), now: now) == "12 m")
    }

    // MARK: - Buttons and keys

    @Test func eachKindHasTheBoardsButtons() {
        let es = InboxQueue.entries(sources())
        func titles(_ k: InboxQueue.Kind, picks: Int = 0) -> [String] { InboxQueue.buttons(es.first { $0.kind == k }!, picks: picks).map(\.title) }
        #expect(titles(.approval) == ["Allow", "Always allow", "Deny", "Open session"])
        #expect(titles(.question, picks: 2) == ["Answer 2", "Skip"])
        #expect(titles(.waiting) == ["Reply…"])
        #expect(titles(.review) == ["Open in Git", "Snooze 1 h"], "no agent can take it: Open in Git is the primary")
        #expect(titles(.message) == ["Reply to Mika", "Done", "Snooze 1 h"])
        var s = sources()
        s.agentReady = [pr(212).id]
        let ready = InboxQueue.entries(s).first { $0.kind == .review }!
        #expect(InboxQueue.buttons(ready).first?.title == "Review it (agent)")
        #expect(InboxQueue.buttons(es.first { $0.kind == .waiting }!).last?.opensWindow == true, "Reply opens the window")
    }

    /// No machine is connected: no agent takes it from here, and it opens on GitHub, not in the window.
    @Test func gitOffOpensThePullRequestOnGitHub() {
        var s = sources()
        s.git = false
        s.agentReady = [pr(212).id]
        let review = InboxQueue.entries(s).first { $0.kind == .review }!
        let buttons = InboxQueue.buttons(review)
        #expect(buttons.map(\.title) == ["Open on GitHub", "Snooze 1 h"])
        #expect(buttons.first?.opensWindow == false)
    }

    @Test func backspaceNeverAnswersAQuestion() {
        let es = InboxQueue.entries(sources())
        #expect(InboxQueue.refusal(es.first { $0.kind == .approval }!) == .deny)
        #expect(InboxQueue.refusal(es.first { $0.kind == .waiting }!) == nil)
        #expect(InboxQueue.refusal(es.first { $0.kind == .question }!) == nil)
        #expect(InboxQueue.refusal(es.first { $0.kind == .review }!) == nil)
    }

    @Test func theKeysAreTheSameOnEveryKind() {
        #expect(InboxQueue.key(code: 36, command: false, otherModifiers: false) == .primary)
        #expect(InboxQueue.key(code: 36, command: true, otherModifiers: false) == .openInWindow)
        #expect(InboxQueue.key(code: 51, command: false, otherModifiers: false) == .refuse)
        #expect(InboxQueue.key(code: 19, command: false, otherModifiers: false) == .pick(2))
        #expect(InboxQueue.key(code: 123, command: false, otherModifiers: false) == .step(-1))
        #expect(InboxQueue.key(code: 48, command: false, otherModifiers: false) == .skip)
        #expect(InboxQueue.key(code: 1, command: false, otherModifiers: false) == .snooze)
        #expect(InboxQueue.key(code: 53, command: false, otherModifiers: false) == .close)
        #expect(InboxQueue.key(code: 13, command: true, otherModifiers: false) == nil, "⌘W is not the Inbox's")
        #expect(InboxQueue.key(code: 36, command: false, otherModifiers: true) == nil)
        #expect(!InboxQueue.repeats(.primary) && InboxQueue.repeats(.step(1)), "one press, one answer")
        #expect(!InboxQueue.settled(since: now, now: now.addingTimeInterval(0.1)))
        #expect(InboxQueue.settled(since: now, now: now.addingTimeInterval(0.5)))
    }

    // MARK: - A visit

    @Test func answeredOnesStayGreenAndTheNextComesUp() {
        let es = InboxQueue.entries(sources())
        var v = InboxVisit()
        v.sync(es, now: now)
        #expect(v.currentEntry(es)?.id == es[0].id)
        v.record(es[0].id, .answered, es, now: now)
        let left = Array(es.dropFirst())
        #expect(v.currentEntry(left)?.id == es[1].id)
        let bar = v.bar(left)
        #expect(bar.segments.count == es.count && bar.segments[0].answered && bar.current == 1)
        #expect(v.position(left) == (1, es.count))
        #expect(!v.isZero(left))
        v.record(es[1].id, .allowed, left, now: now.addingTimeInterval(180))
        #expect(!v.isZero(Array(es.dropFirst(2))), "the rest still wait")
        #expect(v.isZero([]), "and once they are gone too, Inbox zero")
    }

    @Test func theLastAnswerIsInboxZero() {
        let es = Array(InboxQueue.entries(sources()).prefix(2))
        var v = InboxVisit()
        v.sync(es, now: now)
        v.record(es[0].id, .answered, es, now: now)
        v.record(es[1].id, .allowed, [es[1]], now: now.addingTimeInterval(180))
        #expect(v.isZero([]))
        #expect(InboxVisit.headline(answered: 2) == "Both answered. Nothing waits on you.")
        #expect(InboxVisit.headline(answered: 4) == "All four answered. Nothing waits on you.")
        #expect(InboxVisit.summary(v.outcomes, took: v.took) == "1 allowed · 1 answered · in 3 m")
        #expect(InboxVisit.summary([.allowed, .allowed, .approved, .handed], took: 180)
                == "2 allowed · 1 plan approved · 1 handed to an agent · in 3 m")
        #expect(InboxVisit.closing(in: 3, next: "Standup in 12 m") == "Closing in 3 s · next: Standup in 12 m")
    }

    @Test func skipKeepsItQueuedAndStepStopsAtTheEnds() {
        let es = InboxQueue.entries(sources())
        var v = InboxVisit()
        v.sync(es, now: now)
        v.step(-1, es)
        #expect(v.currentEntry(es)?.id == es[0].id)
        v.step(1, es)
        #expect(v.currentEntry(es)?.id == es[1].id)
        v.show(es.last!.id, es)
        v.skip(es)
        #expect(v.currentEntry(es)?.id == es[0].id, "round to the first; the skipped one stays")
        #expect(v.rows(es).count == es.count)
    }

    @Test func closingForgetsTheAnswersAndKeepsThePlace() {
        let es = InboxQueue.entries(sources())
        var v = InboxVisit()
        v.sync(es, now: now)
        v.record(es[0].id, .answered, es, now: now)
        v.step(1, Array(es.dropFirst()))
        let place = v.currentEntry(Array(es.dropFirst()))?.id
        v.end()
        #expect(v.answered.isEmpty)
        #expect(v.currentEntry(Array(es.dropFirst()))?.id == place)
    }

    @Test func aCardThatLeftUnansweredGivesWayToTheNext() {
        let es = InboxQueue.entries(sources())
        var v = InboxVisit()
        v.sync(es, now: now)
        v.show(es[1].id, es)
        let without = es.filter { $0.id != es[1].id }
        #expect(v.currentEntry(without)?.id == es[2].id)
    }

    // MARK: - The compact row

    @Test func aRowHasOneAction() {
        let es = InboxQueue.entries(sources())
        #expect(NotchInboxRow.action(es.first { $0.kind == .approval }!)?.action == .allow)
        #expect(NotchInboxRow.action(es.first { $0.kind == .question }!)?.title == "Answer…")
        #expect(NotchInboxRow.action(es.first { $0.kind == .waiting }!)?.action == .reply)
        #expect(InboxQueue.who(es.first { $0.kind == .waiting }!) == "LUNA-48")
        #expect(InboxQueue.line(es.first { $0.kind == .approval }!) == "wants to run xcodebuild test")
    }

    @Test func aDockedCardSaysItIsAlsoInTheInbox() {
        let e = InboxQueue.entries(sources()).first { $0.kind == .approval }!
        #expect(NotchInboxCard.meta(e, place: .docked(note: "also in Inbox, 1 of 4"), now: now) == "40 s ago · also in Inbox, 1 of 4")
    }
}
