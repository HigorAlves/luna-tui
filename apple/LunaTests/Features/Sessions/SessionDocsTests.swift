import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The inspector's Docs: the Markdown and text Claude wrote or edited this
/// session, a plan, notes, a doc of the repository's, the task list; each
/// write a version, rebuilt from what the tool calls carried.
struct SessionDocsTests {
    private let root = URL(fileURLWithPath: "/w/luna-notch")
    private let home = "/Users/me"

    private func user(_ text: String) -> AgentMessage { AgentMessage(role: .user, text: text) }
    private func tool(_ id: String, _ name: String, _ input: [String: Any]) -> AgentMessage {
        AgentMessage(role: .tool, text: "", tool: ClaudeStream.record(id: id, tool: name, input: input))
    }

    @Test func aWriteAndAnEditCarryTheirText() {
        let w = ClaudeStream.record(id: "1", tool: "Write", input: ["file_path": "/a.md", "content": "# A\n"])
        #expect(w.write == .whole("# A\n"))
        let e = ClaudeStream.record(id: "2", tool: "Edit", input: ["file_path": "/a.md", "old_string": "A", "new_string": "B", "replace_all": true])
        #expect(e.write == .replace(old: "A", new: "B", all: true))
        let p = ClaudeStream.record(id: "3", tool: "ExitPlanMode", input: ["plan": "# Plan\n"])
        #expect(p.write == .plan("# Plan\n") && p.label == "Plan")
        let t = ClaudeStream.record(id: "4", tool: "TodoWrite", input: ["todos": [["content": "Read", "status": "completed"],
                                                                               ["content": "Write", "status": "pending"]]])
        #expect(t.write == .tasks("- [x] Read\n- [ ] Write\n"))
        #expect(ClaudeStream.record(id: "5", tool: "Bash", input: ["command": "ls"]).write == nil)
    }

    @Test func onlyTextFilesAreDocs() {
        #expect(SessionDocs.isDoc("/a/b/plan.md") && SessionDocs.isDoc("/a/NOTES.MARKDOWN") && SessionDocs.isDoc("/a/x.txt"))
        #expect(!SessionDocs.isDoc("/a/HookServer.swift") && !SessionDocs.isDoc("/a/package.json"))
    }

    @Test func versionsAreRebuiltFromWritesThenEdits() {
        let plans = "\(home)/.claude/plans/hook-timeout.md"
        let messages = [
            user("Plan a timeout"),
            tool("w1", "Write", ["file_path": plans, "content": "# Timeout\n\n1. Default 120 s.\n"]),
            user("Revise it"),
            tool("e1", "Edit", ["file_path": plans, "old_string": "120 s", "new_string": "10 min"]),
        ]
        let docs = SessionDocs.collect(messages, root: root, pendingPlan: nil, home: home)
        #expect(docs.count == 1)
        let doc = docs[0]
        #expect(doc.kind == .plan, "~/.claude/plans is where plan mode writes")
        #expect(doc.versions.map(\.number) == [1, 2])
        #expect(doc.versions.map(\.turn) == [1, 2])
        #expect(doc.versions[1].text == "# Timeout\n\n1. Default 10 min.\n")
        #expect(doc.folder == "~/.claude/plans/" && !doc.inProject)
    }

    @Test func anEditWhoseOldTextIsGoneLeavesTheVersionToTheDisk() {
        let path = "/w/luna-notch/docs/hooks.md"
        let messages = [user("x"), tool("e", "Edit", ["file_path": path, "old_string": "missing", "new_string": "n"])]
        let doc = SessionDocs.collect(messages, root: root, pendingPlan: nil, home: home)[0]
        #expect(doc.kind == .edited, "a file of the repository's, edited")
        #expect(doc.versions[0].text == nil)
        #expect(doc.inProject && doc.folder == "docs/")
    }

    @Test func kindsAndOrder() {
        let messages = [
            user("go"),
            tool("n", "Write", ["file_path": "/w/luna-notch/.claude/notes/routing.md", "content": "# R\n"]),
            tool("t", "TodoWrite", ["todos": [["content": "A", "status": "completed"], ["content": "B", "status": "in_progress"]]]),
            tool("c", "Write", ["file_path": "/w/luna-notch/App.swift", "content": "let x = 1"]),
            tool("p", "ExitPlanMode", ["plan": "# Timeout for paused hooks\n\n## Steps\n\n1. One.\n2. Two.\n"]),
        ]
        let docs = SessionDocs.collect(messages, root: root, pendingPlan: "# Timeout for paused hooks\n\n## Steps\n\n1. One.\n2. Two.\n", home: home)
        #expect(docs.map(\.kind) == [.plan, .tasks, .notes], "the plan waiting leads; then newest first; code stays in Changes")
        #expect(docs[0].waiting && docs[0].title == "Timeout for paused hooks")
        #expect(docs[1].tasksDone == (1, 2))
        #expect(docs[2].kind.tag == "NOTES")
    }

    @Test func aPlanFileAndItsExitPlanModeAreOneDoc() {
        let path = "\(home)/.claude/plans/t.md"
        let text = "# T\n\n1. a\n"
        let messages = [user("plan"), tool("w", "Write", ["file_path": path, "content": text]),
                        tool("p", "ExitPlanMode", ["plan": text])]
        let docs = SessionDocs.collect(messages, root: root, pendingPlan: text, home: home)
        #expect(docs.count == 1 && docs[0].path == path && docs[0].waiting)
        #expect(docs[0].versions.count == 1, "the same text again is no new version")
    }

    @Test func aPlansStepsAndLines() {
        let plan = "# T\n\n## Steps\n\n1. a\n2. b\n3. c\n\n## Risks\n\n- r\n"
        #expect(SessionDocs.steps(in: plan) == 3)
        #expect(SessionDocs.lineCount(plan) == 11)
        #expect(SessionDocs.title(of: "Intro\n\n## Second\n") == "Second")
        #expect(SessionDocs.title(of: "no heading") == nil)
    }
}

/// A doc as blocks: what a comment pins to, and what moved between versions.
struct DocBlocksTests {
    static let v1 = """
    # Timeout for paused hooks

    A Stop with background tasks pauses the card.

    ## Steps

    1. Add `pauseTimeout`, default 120 s.
    2. Start a timer in `pause(e, waitingOn:)`.
    4. On timeout, the card closes after 5 s.

    ## Risks

    - The timer outliving its session.
    """

    @Test func blocksCarryTheirLinesAndAnchors() {
        let blocks = DocBlocks.parse(Self.v1)
        #expect(blocks.map(\.anchor) == ["Timeout for paused hooks", "Timeout for paused hooks › ¶1", "Steps",
                                         "Step 1", "Step 2", "Step 4", "Risks", "Risks › •1"])
        #expect(blocks[3].lines == 7...7)
        #expect(blocks[3].kind == .item(number: 1))
        #expect(blocks[3].body == "Add `pauseTimeout`, default 120 s.", "the marker is the gutter's, not the text's")
        #expect(blocks[0].kind == .heading(level: 1))
    }

    @Test func aFenceIsOneBlock() {
        let blocks = DocBlocks.parse("## Code\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n")
        #expect(blocks.count == 2)
        #expect(blocks[1].kind == .code && blocks[1].lines == 3...7)
    }

    @Test func theNextVersionMarksWhatMoved() {
        let v2 = Self.v1.replacingOccurrences(of: "default 120 s", with: "default 10 min, set per project")
            .replacingOccurrences(of: "- The timer outliving its session.\n", with: "")
            .replacingOccurrences(of: "\n- The timer outliving its session.", with: "")
        let changes = DocBlocks.compare(old: Self.v1, new: v2)
        #expect(changes.first { $0.block.anchor == "Step 1" }?.isChanged == true)
        #expect(changes.first { $0.block.anchor == "Step 2" }?.isChanged == false)
        let words = changes.first { $0.block.anchor == "Step 1" }?.words ?? []
        #expect(words.contains(.init(text: "120", mark: .removed)))
        #expect(words.contains(.init(text: "10", mark: .added)))
        #expect(DocBlocks.removed(old: Self.v1, new: v2) == ["Risks › •1"])
    }

    @Test func aCommentsStateFollowsItsBlock() {
        let v2 = Self.v1.replacingOccurrences(of: "closes after 5 s", with: "drops to Idle and stays")
        let versions = [Self.v1, v2]
        #expect(DocBlocks.state(anchor: "Step 4", madeOn: 1, versions: versions) == .addressed(version: 2))
        #expect(DocBlocks.state(anchor: "Step 2", madeOn: 1, versions: versions) == .open)
        #expect(DocBlocks.state(anchor: "Step 9", madeOn: 1, versions: versions) == .outdated)
        #expect(DocBlocks.state(anchor: "Step 4", madeOn: 2, versions: versions) == .open, "made on the newest: nothing moved since")
    }

    @Test func aDocCommentIsAddressedByFileAndBlock() {
        let c = ReviewComment(path: "/Users/me/.claude/plans/hook-timeout.md", lines: 9...9, excerpt: "On timeout, the card closes",
                              kind: .fix, text: "Don't close it.", doc: .init(anchor: "Step 4", version: 1))
        #expect(c.place == "hook-timeout.md › Step 4")
        let message = DiffReview.message([c], root: URL(fileURLWithPath: "/w/luna-notch"), to: .nextTurn)
        #expect(message.contains("1. [Fix] /Users/me/.claude/plans/hook-timeout.md › Step 4\n> On timeout, the card closes\nDon't close it."))
        #expect(!message.contains("L9"), "a doc comment names its block, not a line: it survives a rewrite")
    }

    @Test func aPlanReviewKeepsPlanning() {
        let c = ReviewComment(path: "/p/plan.md", lines: nil, excerpt: "", kind: .question, text: "Why 120 s?",
                              doc: .init(anchor: "Step 2", version: 1))
        let words = DiffReview.planReview([c], root: URL(fileURLWithPath: "/w"))
        #expect(words.hasPrefix("Not yet: revise the plan with this review, rewrite the plan file, then ask again."))
        #expect(words.contains("[Question] /p/plan.md › Step 2"))
    }
}
