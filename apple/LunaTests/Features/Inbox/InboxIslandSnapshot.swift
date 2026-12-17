import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Renders the Inbox's card queue to PNGs for a person to compare with the
/// Inbox study (docs/design/island/island-redesign.html, "Inbox"; the canvas's
/// NotchInbox board): a command to allow, a question picked with a number, a
/// plan to approve, a review with a P0 message riding under it, and Inbox
/// zero. The queue is handed to the deck; nothing is read or sent. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/InboxIslandSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct InboxIslandSnapshot {
    private func write(_ view: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        NSAppearance.current = NSAppearance(named: .darkAqua)
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).lunaEnvironment())
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func island(_ state: IslandState, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            IslandShape(width: IslandConst.expandedWidth, height: height, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            IslandContentView(state: state).frame(width: IslandConst.expandedWidth, height: height)
            BotPlacement(state: state, islandW: IslandConst.expandedWidth, islandH: height)
        }
        .frame(width: IslandConst.expandedWidth, height: height, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#5B5A82"))
    }

    private func ago(_ s: TimeInterval) -> Date { Date().addingTimeInterval(-s) }

    private func sources(_ now: Date) -> InboxQueue.Sources {
        var s = InboxQueue.Sources(now: now)
        s.approvals = [ApprovalInfo(sessionId: "codex-1", tool: "Bash", command: "xcodebuild -project Luna.xcodeproj -scheme Luna test",
                                    since: ago(40), reason: "Run the suite to check the Usage fix.")]
        var q = PendingQuestion(sessionId: "claude-2", items: [
            .init(header: "Cards", question: "Which stale cards should the notch put away?",
                  options: ["Ended sessions", "Idle over 1 hour", "Answered in the terminal"], multiSelect: true),
            .init(header: "When", question: "When should it put them away?", options: ["At once", "After a minute"])])
        q.answerable = true
        q.since = ago(30)
        s.questions = [q]
        let plan = UUID()
        s.board = [Inbox.Item(kind: .waiting, taskId: plan, since: ago(3120), ticket: "LUNA-48", text: "waits on you: Board: fixed stages")]
        s.tickets[plan] = InboxQueue.Ticket(display: "LUNA-48", title: "Board: fixed stages", project: "luna-notch", stage: "Triage",
                                            priority: .high,
                                            criteria: ["Eight stages, no column editor", "Approve is a click", "Saved boards move over", "Per-stage limits"]
                                                .map { BoardCheck(text: $0, done: true) },
                                            estimateMinutes: 180, subtasks: 3, canStart: true)
        var review = GitHubPullRequest(repository: "acme/pandacode", number: 212, title: "Warm agents keep their MCP host between turns",
                                       url: URL(string: "https://github.com/acme/pandacode/pull/212")!, author: "mkato", branch: "warm",
                                       isDraft: false, updatedAt: ago(3 * 86400), checks: .passing, review: .required, hasConflicts: false)
        review.base = "main"
        review.createdAt = ago(3 * 86400)
        s.reviews = [review]
        s.agentReady = [review.id]
        s.messages = [InboxQueue.Message(source: .slack, itemId: "C1:1", author: "Mika", place: "#incidents",
                                         text: "beta.14 crashes on wake for two of us", since: ago(12 * 60))]
        s.askers["codex-1"] = InboxQueue.Asker(who: "Codex in the assistant", project: "luna-notch")
        s.askers["claude-2"] = InboxQueue.Asker(who: "Hook state hardening")
        return s
    }

    @Test func render() throws {
        let state = IslandState.shared, deck = InboxDeck.shared
        let saved = (state.mode, state.view, deck.source)
        defer { deck.source = saved.2; deck.preview(InboxVisit()); state.setMode(saved.0); state.setView(saved.1) }
        // One queue, read once: its ids stay the same on every read.
        let fixed = sources(Date())
        deck.source = { now in var s = fixed; s.now = now; return s }
        state.setMode(.expanded)
        state.setView(.inbox)

        let es = deck.entries()
        // The board's order: allow, question, plan, review (the P0 rides along).
        let order = [es.first { $0.kind == .approval }!, es.first { $0.kind == .question }!,
                     es.first { $0.kind == .plan }!, es.first { $0.kind == .review }!]
        let names = ["inbox-1-allow", "inbox-2-question", "inbox-3-plan", "inbox-4-review"]
        for (i, e) in order.enumerated() {
            var v = InboxVisit()
            v.sync(es)
            for done in order.prefix(i) { v.record(done.id, .allowed, es) }
            v.show(e.id, es)
            deck.preview(v)
            if e.kind == .question, let q = e.question {
                for pick in [q.options[0], q.options[2]] where !IslandDrafts.shared.picks(for: q.stepId).contains(pick) {
                    IslandDrafts.shared.togglePick(pick, for: q.stepId)
                }
            }
            try write(island(state, height: IslandConst.viewLayouts[.inbox]!.height), names[i])
        }

        // Inbox zero: all four answered.
        var v = InboxVisit()
        v.sync(es, now: ago(180))
        let outcomes: [InboxVisit.Outcome] = [.allowed, .allowed, .approved, .handed, .snoozed]
        for (e, o) in zip(es, outcomes) { v.record(e.id, o, es, now: Date()) }
        deck.source = { InboxQueue.Sources(now: $0) }
        deck.preview(v, closingIn: 3)
        state.setView(.inboxZero)
        try write(island(state, height: IslandConst.viewLayouts[.inboxZero]!.height), "inbox-5-zero")
    }
}
