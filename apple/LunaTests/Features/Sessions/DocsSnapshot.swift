import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the inspector's Docs to PNGs for a person to compare with the
/// session study ("Inspector — Docs", "Docs — comment, send back, read the
/// next version", the plan card), light and dark. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct DocsSnapshot {
    static let plans = NSHomeDirectory() + "/.claude/plans/hook-timeout.md"
    static let v1 = """
    # Timeout for paused hooks

    A Stop with background tasks pauses the card. Nothing un-pauses it if a task never reports, so the notch waits forever.

    ## Steps

    1. Add `pauseTimeout` to `HookServer.Config`, default 120 s.
    2. Start a timer in `pause(e, waitingOn:)`; when it fires, call `finish(e)` with `.timedOut`.
    3. Cancel the timer on `SubagentStop` or a matching `PostToolUse`.
    4. On timeout, the notch card reads *Timed out waiting on 2 tasks* and closes after 5 s.
    5. Tests: `pauseTimesOut`, `timerCancelledOnReport`.
    6. Add the setting under Hooks in Settings.

    ## Risks

    - The timer outliving its session if SessionEnd arrives first.
    """
    static let v2 = v1.replacingOccurrences(of: "default 120 s", with: "default 10 min, set per project")
        .replacingOccurrences(of: "reads *Timed out waiting on 2 tasks* and closes after 5 s", with: "drops to Idle and stays, so you can still answer from the notch")

    /// A plan Claude rewrote nine times, with what draws widest: a long path in a fence, a table, a numbered heading.
    static var many: SessionDoc {
        let text = """
        # Docs for the session window

        ## 4. Tests

        `SessionDocsTests`, `PlanApprovalTests`, `InspectorDocsTests`, and a `DocsSnapshot` that renders the Docs tab, the reader and the plan card in light and dark.

        ```
        /Users/someone/Library/Developer/Xcode/DerivedData/Luna-fukkxziyzyohkbcicrrgkxxsberi/Build/Products/Debug/Luna.app
        ```

        | Answer | What it does |
        |---|---|
        | Send review · keep planning | Denies it with the review as its words; Claude stays in plan mode and rewrites the plan as the next version. |
        """
        return SessionDoc(path: plans, kind: .plan, versions: (1...9).map { .init(number: $0, turn: $0, text: text, added: 1, removed: 0) },
                          folder: "~/.claude/plans/", inProject: false)
    }

    /// The notes a session wrote in the report that found the overflow.
    static var report: SessionDoc {
        let url = LunaSources.testsRoot.appendingPathComponent("Support/Fixtures/branch-notes.md")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return SessionDoc(path: "/w/luna-notch/docs/BRANCH-session-docs.md", kind: .notes,
                          versions: [.init(number: 1, turn: 1, text: text, added: 46, removed: 0)], folder: "docs/", inProject: true)
    }

    private func session(waiting: String) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Timeout for paused hooks", mode: "plan")
        func tool(_ id: String, _ name: String, _ input: [String: Any]) -> AgentMessage {
            AgentMessage(role: .tool, text: "", tool: ClaudeStream.record(id: id, tool: name, input: input))
        }
        s.messages = [
            AgentMessage(role: .user, text: "A paused Stop can hang forever. Plan a timeout before touching code."),
            tool("w1", "Write", ["file_path": Self.plans, "content": Self.v1]),
            tool("p1", "ExitPlanMode", ["plan": Self.v1]),
            AgentMessage(role: .user, text: "Review"),
            tool("n1", "Write", ["file_path": "/w/luna-notch/.claude/notes/routing-findings.md", "content": (1...31).map { "line \($0)" }.joined(separator: "\n") + "\n"]),
            tool("t1", "TodoWrite", ["todos": (1...6).map { ["content": "Task \($0)", "status": $0 <= 3 ? "completed" : "pending"] }]),
            AgentMessage(role: .user, text: "Again"),
            tool("e1", "Edit", ["file_path": "/w/luna-notch/docs/hooks.md", "old_string": "x", "new_string": "y"]),
            tool("e2", "Edit", ["file_path": Self.plans, "old_string": "default 120 s", "new_string": "default 10 min, set per project"]),
            tool("e3", "Edit", ["file_path": Self.plans, "old_string": "reads *Timed out waiting on 2 tasks* and closes after 5 s",
                                "new_string": "drops to Idle and stays, so you can still answer from the notch"]),
        ]
        s.status = .approval
        s.pendingApproval = AgentApproval(id: UUID().uuidString, kind: .plan, detail: "Timeout for paused hooks", reason: nil, plan: waiting)
        return s
    }

    @Test func renderDocs() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let s = session(waiting: Self.v2)
        let docs = SessionDocs.collect(s.messages, root: s.cwd, pendingPlan: Self.v2)
        let plan = try #require(docs.first)
        // Two comments sent on v1, one waiting on v2.
        let ask = ReviewComment(path: Self.plans, lines: 8...8, excerpt: "Add `pauseTimeout`", kind: .question,
                                text: "Why 120 s? Release builds here run 4–6 minutes in the background.", doc: .init(anchor: "Step 1", version: 1))
        let fix = ReviewComment(path: Self.plans, lines: 11...11, excerpt: "On timeout", kind: .fix,
                                text: "Don't close it. Keep the card, drop to Idle, and let me still answer from the notch.", doc: .init(anchor: "Step 4", version: 1))
        ReviewTray.shared.add(ask, for: s.id); ReviewTray.shared.add(fix, for: s.id)
        _ = ReviewTray.shared.take([ask.id, fix.id], for: s.id)
        ReviewTray.shared.add(ReviewComment(path: Self.plans, lines: 9...9, excerpt: "Start a timer", kind: .nit,
                                            text: "Name it pauseTimer.", doc: .init(anchor: "Step 2", version: 2)), for: s.id)
        defer { ReviewTray.shared.clear(s.id); for c in ReviewTray.shared.sent[s.id] ?? [] { ReviewTray.shared.resolve(c.id, for: s.id) } }

        let list = InspectorSelection()
        var reportSession = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Notes")
        reportSession.messages = [AgentMessage(role: .user, text: "Write the branch notes"),
                                  AgentMessage(role: .tool, text: "", tool: ClaudeStream.record(id: "r", tool: "Write", input: [
                                      "file_path": Self.report.path, "content": Self.report.latest?.text ?? ""]))]
        let reportSelection = InspectorSelection()
        reportSelection.doc = Self.report.path
        let shots: [(String, AnyView, CGSize)] = [
            ("docs-list", AnyView(AgentInspector(session: s, tab: .docs).environment(list)), CGSize(width: 480, height: 900)),
            ("docs-reader-commenting", AnyView(DocReader(session: s, doc: plan, onBack: {}, onReview: { _, _ in true }, version: 1,
                                                         picking: "Step 4", draft: "Don't close it. Keep the card, drop to Idle.")),
             CGSize(width: 520, height: 900)),
            ("docs-reader-next-version", AnyView(DocReader(session: s, doc: plan, onBack: {}, onReview: { _, _ in true })), CGSize(width: 520, height: 900)),
            ("docs-reader-source", AnyView(DocReaderSource(session: s, doc: plan)), CGSize(width: 520, height: 700)),
            // The inspector at its narrowest: nothing may run past its edge.
            ("docs-narrow-list", AnyView(AgentInspector(session: s, tab: .docs).environment(InspectorSelection())), CGSize(width: 360, height: 900)),
            ("docs-narrow-commenting", AnyView(DocReader(session: s, doc: plan, onBack: {}, onReview: { _, _ in true }, version: 1,
                                                         picking: "Step 4", draft: "do you think we have enough test coverage?")),
             CGSize(width: 360, height: 900)),
            ("docs-narrow-many", AnyView(DocReader(session: s, doc: Self.many, onBack: {}, onReview: { _, _ in true },
                                                   picking: "Steps › ¶1", draft: "do you think we have enough test coverage?")),
             CGSize(width: 360, height: 900)),
            // The doc from the report: a branch's notes, its "4. Tests" heading picked.
            ("docs-report-460", AnyView(DocReader(session: s, doc: Self.report, onBack: {}, onReview: { _, _ in true },
                                                  picking: "4. Tests", draft: "do you think we have enought test covverage?")),
             CGSize(width: 460, height: 1400)),
            ("docs-report-360", AnyView(DocReader(session: s, doc: Self.report, onBack: {}, onReview: { _, _ in true },
                                                  picking: "4. Tests", draft: "do you think we have enought test covverage?")),
             CGSize(width: 360, height: 1600)),
            ("docs-report-inspector", AnyView(AgentInspector(session: reportSession, tab: .docs,
                                                             pullRequest: SessionPullRequest.parse(Data(SessionPullRequestTests.json.utf8)))
                .environment(reportSelection)), CGSize(width: 460, height: 900)),
            ("docs-plan-card", AnyView(PlanCard(plan: Self.v2, doc: plan, comments: 3, onOpen: {}, onApprove: {}).padding(20)),
             CGSize(width: 640, height: 160)),
        ]
        for (name, shot, size) in shots {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let host = NSHostingView(rootView: shot.frame(width: size.width, height: size.height).background(SettingsTheme.page).lunaEnvironment())
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = host.appearance
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(look).png"))
            }
        }
    }
}

/// The reader opened on Source, for the snapshot.
private struct DocReaderSource: View {
    let session: AgentSession
    let doc: SessionDoc
    var body: some View { DocReader(session: session, doc: doc, onBack: {}, onReview: { _, _ in true }, version: 1, picking: "Step 1", source: true) }
}
