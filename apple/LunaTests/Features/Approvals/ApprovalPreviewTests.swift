import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The diff inside an edit's approval (Labs: Session tools, pin 20): what
/// the request would change, as the thread's diffs draw it, cut short.
struct ApprovalPreviewTests {
    @Test func anEditBecomesDiffLines() throws {
        let p = try #require(ApprovalPreview.make(tool: "Edit", input: [
            "file_path": "/repo/HookServer.swift", "old_string": "a\nheld[id]?.resume(nil)\nc", "new_string": "a\nguard let h = held.removeValue(forKey: id)\nelse { return }\nc"],
            cwd: "/repo"))
        guard case .diff(let file, let lines, let more) = p.body else { Issue.record("not a diff"); return }
        #expect(file == "HookServer.swift")
        #expect(lines == Diff.lines(old: "a\nheld[id]?.resume(nil)\nc", new: "a\nguard let h = held.removeValue(forKey: id)\nelse { return }\nc"))
        #expect(more == 0)
        #expect(p.added == 2 && p.removed == 1)
        #expect(p.counts == "+2 −1")
    }

    @Test func aLongChangeIsCutToEightLines() throws {
        let new = (1...12).map { "line \($0)" }.joined(separator: "\n")
        let p = try #require(ApprovalPreview.make(tool: "Write", input: ["file_path": "/repo/a.txt", "content": new], cwd: "/repo"))
        guard case .diff(_, let lines, let more) = p.body else { Issue.record("not a diff"); return }
        #expect(lines.count == ApprovalPreview.shownLines)
        #expect(lines.allSatisfy { $0.mark == .added }, "a new file is all added")
        #expect(more == 4)
        #expect(ApprovalPreview.moreLine(more) == "⋯ 4 more lines")
        #expect(ApprovalPreview.moreLine(1) == "⋯ 1 more line")
        #expect(ApprovalPreview.moreLine(0) == nil)
        #expect(p.added == 12, "the counts are the whole change's")
        #expect(p.all.count == 12, "the whole change, for Show all")
    }

    @Test func aMultiEditJoinsItsEdits() throws {
        let p = try #require(ApprovalPreview.make(tool: "MultiEdit", input: [
            "file_path": "/repo/x.swift",
            "edits": [["old_string": "a", "new_string": "b"], ["old_string": "c", "new_string": "d"]]], cwd: "/repo"))
        guard case .diff(_, let lines, _) = p.body else { Issue.record("not a diff"); return }
        #expect(lines.map(\.mark) == [.removed, .added, .hunk, .removed, .added])
    }

    @Test func aCommandShowsWholeWithItsFolder() throws {
        let command = "swift test --filter HookServer && echo 'a very long tail that must not be cut at forty characters'"
        let p = try #require(ApprovalPreview.make(tool: "Bash", input: ["command": command], cwd: "/Users/me/repo"))
        #expect(p.body == .command(command, folder: "/Users/me/repo"))
        let noFolder = try #require(ApprovalPreview.make(tool: "Bash", input: ["command": "ls"], cwd: ""))
        #expect(noFolder.body == .command("ls", folder: nil))
    }

    @Test func anythingElseHasNoPreview() {
        #expect(ApprovalPreview.make(tool: "WebFetch", input: ["url": "https://x"], cwd: "/repo") == nil)
        #expect(ApprovalPreview.make(tool: "Edit", input: ["file_path": "/repo/a"], cwd: "/repo") == nil, "Codex's grant names a folder, no change")
    }

    @Test func theHeldApprovalCarriesIt() {
        // Pure: the request's own payload makes it, as `processPermissionRequest` does.
        let payload: [String: Any] = ["tool_name": "Edit", "cwd": "/repo",
                                      "tool_input": ["file_path": "/repo/a.swift", "old_string": "x", "new_string": "y"]]
        #expect(ApprovalPreview.make(payload: payload)?.added == 1)
    }
}
