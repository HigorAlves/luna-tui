import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The inspector's Docs as words: the tab, each row's lines, the versions
/// card, a comment's line, and what the session's status says of a plan.
struct InspectorDocsTests {
    private func doc(_ kind: SessionDoc.Kind, path: String = "/w/a.md", versions: [SessionDoc.Version], waiting: Bool = false,
                     folder: String = "docs/", inProject: Bool = true) -> SessionDoc {
        var d = SessionDoc(path: path, kind: kind, versions: versions, folder: folder, inProject: inProject)
        d.waiting = waiting
        return d
    }
    private func v(_ n: Int, turn: Int, _ text: String? = "# T\n\n1. a\n", added: Int = 3, removed: Int = 0) -> SessionDoc.Version {
        .init(number: n, turn: turn, text: text, added: added, removed: removed)
    }

    @Test func docsIsATabAfterChanges() {
        #expect(InspectorTab.shown(pullRequest: nil) == [.changes, .docs, .shell, .session])
        #expect(InspectorTab.docs.title() == "Docs")
        #expect(InspectorTab.docs.count(changes: 3, commands: 1, docs: 4) == 4)
        #expect(InspectorTab.docs.count(changes: 3, commands: 1, docs: 0) == nil)
        #expect(InspectorTab.changes.count(changes: 3, commands: 1, docs: 4) == 3)
    }

    @Test func eachRowSaysWhatItIs() {
        let plan = doc(.plan, versions: [v(1, turn: 1), v(2, turn: 3)], waiting: true)
        #expect(DocWords.subline(plan) == "v2 · rewritten in turn 3 after your review · approve or comment")
        let first = doc(.plan, versions: [v(1, turn: 1)], waiting: true)
        #expect(DocWords.subline(first) == "v1 · turn 1 · approve or comment")
        let notes = doc(.notes, versions: [v(1, turn: 2, "a\nb\nc\n")])
        #expect(DocWords.subline(notes) == "Turn 2 · 3 lines")
        let edited = doc(.edited, versions: [v(1, turn: 3, nil, added: 14, removed: 2)])
        #expect(DocWords.subline(edited) == "Turn 3 · +14 −2 · also in Changes")
        let tasks = doc(.tasks, path: "", versions: [v(1, turn: 1, "- [x] a\n- [ ] b\n- [x] c\n")])
        #expect(DocWords.subline(tasks) == "2 of 3 done · updates live")
        #expect(DocWords.place(notes) == "docs/ · in the folder")
        #expect(DocWords.place(doc(.plan, versions: [], folder: "~/.claude/plans/", inProject: false)) == "~/.claude/plans/")
    }

    @Test func theReadersHeaderSaysWhichVersionAndWhere() {
        let plan = doc(.plan, versions: [v(1, turn: 1)], folder: "~/.claude/plans/", inProject: false)
        #expect(DocWords.header(plan, version: 1) == "v1 · turn 1 · outside the folder")
        let notes = doc(.notes, versions: [v(1, turn: 2), v(2, turn: 4)])
        #expect(DocWords.header(notes, version: 2) == "v2 · turn 4 · in the folder")
    }

    @Test func aVersionsLineCountsTheStepsThatMoved() {
        let v1 = "# T\n\n## Steps\n\n1. a\n2. b\n3. c\n"
        let v2 = "# T\n\n## Steps\n\n1. a\n2. B\n3. C\n"
        #expect(DocWords.versionLine(texts: [v1, v2], version: 2, turn: 3) == "turn 3 · 2 steps changed")
        #expect(DocWords.versionLine(texts: [v1, v2], version: 1, turn: 1) == "turn 1 · first draft")
    }

    @Test func aCommentsLineFollowsItsState() {
        #expect(DocWords.state(.addressed(version: 2)) == "Addressed in v2")
        #expect(DocWords.state(.outdated) == "Outdated")
        #expect(DocWords.state(.open) == "Sent in your review")
    }

    /// A plan waiting is "Plan ready", in the header and the sidebar.
    @Test func aWaitingPlanIsPlanReady() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"))
        s.status = .approval
        #expect(s.statusLabel == "Needs approval")
        s.pendingApproval = AgentApproval(id: "1", kind: .plan, detail: "T", reason: nil, plan: "# T\n")
        #expect(s.statusLabel == "Plan ready")
        #expect(SessionGroups.make(own: [s], terminal: []).first?.rows.first?.subline.contains("Plan ready") == true)
    }

    /// Doc comments that went stay, so the next version can say what became of them.
    @MainActor
    @Test func aSentDocCommentIsKeptForTheNextVersion() async {
        let tray = ReviewTray()
        let session = UUID()
        let docComment = ReviewComment(path: "/p.md", lines: nil, excerpt: "", kind: .fix, text: "x", doc: .init(anchor: "Step 1", version: 1))
        let code = ReviewComment(path: "/a.swift", lines: 1...1, excerpt: "", kind: .nit, text: "y")
        tray.add(docComment, for: session); tray.add(code, for: session)
        await tray.send(for: session) { _ in true }
        #expect(tray.comments[session] == nil)
        #expect(tray.sent[session]?.map(\.id) == [docComment.id], "only a doc's comments are kept")
        tray.resolve(docComment.id, for: session)
        #expect(tray.sent[session]?.isEmpty != false)
    }
}
