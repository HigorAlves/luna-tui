import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Changes as lines: Claude's old/new snippets and Codex's unified diffs
/// end up the same way on screen.
struct DiffTests {
    @Test func anEditIsRemovedThenAdded() {
        let lines = Diff.lines(old: "hello world", new: "goodbye world")
        #expect(lines == [DiffLine(mark: .removed, text: "hello world"), DiffLine(mark: .added, text: "goodbye world")])
        #expect(Diff.counts(lines) == (added: 1, removed: 1))
    }

    @Test func unchangedLinesStayAsContext() {
        let lines = Diff.lines(old: "a\nb\nc", new: "a\nB\nc")
        #expect(lines.map(\.mark) == [.same, .removed, .added, .same])
    }

    @Test func aWriteIsAllAdded() {
        #expect(Diff.lines(old: "", new: "one\ntwo").map(\.mark) == [.added, .added])
    }

    @Test func aUnifiedDiffKeepsItsMarks() {
        let unified = "--- a/x.ts\n+++ b/x.ts\n@@ -8,5 +8,7 @@ const C = [\n export f() {\n+  const today = 1;\n+  if (x) throw;\n   return 0;\n-  old\n }"
        let lines = Diff.lines(unified: unified)
        #expect(lines.first == DiffLine(mark: .hunk, text: "@@ -8,5 +8,7 @@ const C = ["))
        #expect(lines.map(\.mark) == [.hunk, .same, .added, .added, .same, .removed, .same])
        #expect(Diff.counts(lines) == (added: 2, removed: 1))
    }
}
