import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The inspector's decisions: the tabs' counts, Changes as a tree with its
/// letters and scope, a diff's numbers and folds, Shell's exits and tails,
/// and the Session's meters.
struct InspectorPartsTests {
    private let root = URL(fileURLWithPath: "/w/luna")

    private func edit(_ id: String, _ path: String, old: String, new: String, write: Bool = false) -> ToolRecord {
        ToolRecord(id: id, kind: .edit, label: "\(write ? "Write" : "Edit") · \((path as NSString).lastPathComponent)", detail: path,
                   diff: Diff.lines(old: old, new: new), finished: true)
    }

    @Test func theTabsCountWhatTheyHold() {
        #expect(InspectorTab.changes.label(changes: 3, commands: 4) == "Changes 3")
        #expect(InspectorTab.shell.label(changes: 3, commands: 4) == "Shell 4")
        #expect(InspectorTab.changes.label(changes: 0, commands: 0) == "Changes")
        #expect(InspectorTab.session.label(changes: 3, commands: 4) == "Session")
    }

    @Test func changesAreGroupedByFolderWithTheirLetter() {
        let tools = [edit("1", "/w/luna/apple/Luna/Services/HookServer.swift", old: "a", new: "b"),
                     edit("2", "/w/luna/plugin/luna/hooks/register.js", old: "x", new: "y"),
                     edit("3", "/w/luna/apple/Luna/Services/ModBridge.swift", old: "", new: "one\ntwo", write: true),
                     edit("4", "/w/luna/README.md", old: "r", new: "s")]
        let folders = ChangeTree.folders(tools, root: root)
        #expect(folders.map(\.path) == ["apple/Luna/Services", "plugin/luna/hooks", ""])
        #expect(folders[0].files.map(\.name) == ["HookServer.swift", "ModBridge.swift"])
        #expect(folders[0].files.map(\.status) == [.modified, .added], "a Write that only adds is a new file")
        #expect(ChangeTree.relative("/elsewhere/x", to: "/w/luna") == "/elsewhere/x", "outside the project keeps its whole path")
    }

    @Test func theScopeIsTheSessionOrTheLastTurn() {
        let a = edit("1", "/w/luna/a.swift", old: "a", new: "b"), b = edit("2", "/w/luna/b.swift", old: "a", new: "b")
        let messages = [AgentMessage(role: .user, text: "one"), AgentMessage(role: .tool, text: a.label, tool: a),
                        AgentMessage(role: .user, text: "two"), AgentMessage(role: .tool, text: b.label, tool: b)]
        #expect(ChangeScope.session.tools(messages).map(\.id) == ["1", "2"])
        #expect(ChangeScope.lastTurn.tools(messages).map(\.id) == ["2"])
        #expect(ChangeScope.lastTurn.tools([]).isEmpty)
    }

    /// Codex's unified diff carries hunk headers; the numbers follow them.
    @Test func linesAreNumberedFromTheHunkHeader() {
        let lines = Diff.lines(unified: "@@ -411,3 +411,4 @@\n func cancelHeld() {\n-    held[id]?.resume(nil)\n+    guard let h = held.removeValue(forKey: id)\n+    else { return }\n }")
        let n = NumberedDiff.numbered(lines)
        #expect(n.map(\.old) == [nil, 411, 412, nil, nil, 413])
        #expect(n.map(\.new) == [nil, 411, nil, 412, 413, 414])
        #expect(NumberedDiff.hunkStarts("@@ -7 +9,2 @@") == (7, 9))
        #expect(NumberedDiff.numbered(Diff.lines(old: "a", new: "b")).allSatisfy { $0.old == nil && $0.new == nil },
                "Claude's Edit has no header, so no numbers")
    }

    @Test func longUnchangedRunsFoldAndOpen() {
        let same = (1...20).map { DiffLine(mark: .same, text: "s\($0)") }
        let lines = [DiffLine(mark: .added, text: "top")] + same + [DiffLine(mark: .removed, text: "bottom")]
        let rows = NumberedDiff.rows(lines)
        #expect(rows.count == 1 + 3 + 1 + 3 + 1)
        #expect(rows[4] == .fold(count: 14, from: 4))
        #expect(NumberedDiff.rows(lines, opened: [4]).count == lines.count, "an opened fold shows every line")
        let short = [DiffLine(mark: .added, text: "a")] + same.prefix(7) + [DiffLine(mark: .added, text: "b")]
        #expect(!NumberedDiff.rows(Array(short)).contains { if case .fold = $0 { true } else { false } }, "seven lines stay")
        let leading = same + [DiffLine(mark: .added, text: "end")]
        #expect(NumberedDiff.rows(leading).first == .fold(count: 17, from: 0), "a run at the start keeps only its trailing lines")
    }

    @Test func shellRowsSayTheirExitTimeAndTail() {
        let t0 = Date(timeIntervalSince1970: 0)
        var bad = ToolRecord(id: "1", kind: .command, label: "Run · xcodebuild", detail: "xcodebuild test",
                             output: "one\ntwo\nthree\nfour\n** TEST FAILED **", isError: true, finished: true)
        bad.exitCode = 65; bad.startedAt = t0; bad.endedAt = t0.addingTimeInterval(72)
        let ok = ToolRecord(id: "2", kind: .command, label: "Run · ls", detail: "ls", output: "a", finished: true)
        let running = ToolRecord(id: "3", kind: .command, label: "Run · sleep", detail: "sleep 9")
        let rows = ShellLog.rows(from: [bad, ok, running])
        #expect(rows.map(\.status) == ["exit 65", "exit 0", nil])
        #expect(rows[0].tail == ["three", "four", "** TEST FAILED **"])
        #expect(rows[0].duration == 72)
        #expect(ShellLog.counts(rows) == (3, 1))
    }

    @Test func theSessionsMetersReadTheContextAndTheLimits() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let soon = now.addingTimeInterval(3600), later = now.addingTimeInterval(3 * 86_400)
        let meters = SessionMeters.meters(contextUsed: 76_000, contextWindow: 200_000,
                                          limits: [RateLimitWindow(kind: "five_hour", percentUsed: 84, resetsAt: soon),
                                                   RateLimitWindow(kind: "seven_day", percentUsed: 31, resetsAt: nil)], now: now)
        #expect(meters.map(\.label) == ["Context", "5h", "7d"])
        #expect(meters[0].detail == "76K of 200K" && meters[0].fraction == 0.38 && !meters[0].warn)
        #expect(meters[1].warn, "past 80 % is drawn in the approval colour")
        #expect(meters[1].detail.hasPrefix("84% · resets "))
        #expect(meters[2].detail == "31%")
        #expect(SessionMeters.meters(contextUsed: 5, contextWindow: nil, limits: []).isEmpty)
        #expect(SessionMeters.resets(later, now: now) == later.formatted(.dateTime.weekday(.abbreviated)))
    }

    @Test func tabsCarryTheirCountApartAsAPill() {
        #expect(InspectorTab.changes.title() == "Changes" && InspectorTab.changes.count(changes: 4, commands: 2) == 4)
        #expect(InspectorTab.shell.count(changes: 4, commands: 2) == 2)
        #expect(InspectorTab.shell.count(changes: 4, commands: 0) == nil, "no pill at zero")
        #expect(InspectorTab.pull.title(pullRequest: 29) == "PR #29" && InspectorTab.pull.count(changes: 4, commands: 2) == nil)
        #expect(InspectorTab.session.count(changes: 4, commands: 2) == nil)
    }

    @Test func theSummaryBarSplitsAddedFromRemoved() {
        #expect(ChangeSummary.addedShare(added: 71, removed: 12) == 71.0 / 83)
        #expect(ChangeSummary.addedShare(added: 0, removed: 0) == 0)
        #expect(ChangeSummary.addedShare(added: 5, removed: 0) == 1)
    }

    @Test func previousAndNextFileWalkTheList() {
        let files = ["/a", "/b", "/c"].map { ChangeTree.File(path: $0, status: .modified, added: 1, removed: 0) }
        #expect(ChangeTree.neighbour(of: "/b", in: files, step: 1) == "/c")
        #expect(ChangeTree.neighbour(of: "/b", in: files, step: -1) == "/a")
        #expect(ChangeTree.neighbour(of: "/c", in: files, step: 1) == nil, "nothing past the end")
        #expect(ChangeTree.neighbour(of: "/a", in: files, step: -1) == nil)
        #expect(ChangeTree.neighbour(of: nil, in: files, step: 1) == "/a")
    }

    @Test func aFilesFooterNamesItsEditsAndTurns() {
        let a = edit("1", "/w/luna/a.swift", old: "a", new: "b"), b = edit("2", "/w/luna/b.swift", old: "a", new: "b")
        let a2 = edit("3", "/w/luna/a.swift", old: "b", new: "c")
        let messages = [AgentMessage(role: .user, text: "one"), AgentMessage(role: .tool, text: "", tool: a),
                        AgentMessage(role: .user, text: "two"), AgentMessage(role: .tool, text: "", tool: b),
                        AgentMessage(role: .user, text: "three"), AgentMessage(role: .tool, text: "", tool: a2)]
        #expect(FileHistory.turns(editing: "/w/luna/a.swift", in: messages) == [1, 3])
        #expect(FileHistory.line(edits: 2, turns: [1, 3]) == "From 2 edits in turns 1 and 3")
        #expect(FileHistory.line(edits: 1, turns: [2]) == "From 1 edit in turn 2")
        #expect(FileHistory.line(edits: 3, turns: [1, 2, 4]) == "From 3 edits in turns 1, 2 and 4")
        #expect(FileHistory.line(edits: 3, turns: []) == "From 3 edits")
    }

    @Test func shellFiltersTotalsAndSaysEachRowsMeta() {
        let t0 = Date(timeIntervalSince1970: 0)
        var bad = ToolRecord(id: "1", kind: .command, label: "Run · x", detail: "xcodebuild", output: "a\nerror: boom", isError: true, finished: true)
        bad.exitCode = 65; bad.startedAt = t0; bad.endedAt = t0.addingTimeInterval(72)
        var ok = ToolRecord(id: "2", kind: .command, label: "Run · git", detail: "git status --short", output: "a\nb\nc", finished: true)
        ok.startedAt = t0; ok.endedAt = t0.addingTimeInterval(0.2)
        var running = ToolRecord(id: "3", kind: .command, label: "Run · sleep", detail: "sleep 9")
        running.startedAt = t0
        let rows = ShellLog.rows(from: [bad, ok, running])
        #expect(ShellLog.Filter.all.apply(rows).count == 3)
        #expect(ShellLog.Filter.failed.apply(rows).map(\.id) == ["1"], "a running command has not failed")
        #expect(abs(ShellLog.total(rows) - 72.2) < 0.001)
        #expect(ShellLog.duration(0.2) == "0.2 s" && ShellLog.duration(6.4) == "6.4 s" && ShellLog.duration(24) == "24 s")
        #expect(ShellLog.duration(108) == "1 m 48 s")
        #expect(rows[0].meta() == "exit 65 · 1 m 12 s · 2 lines")
        #expect(rows[1].meta() == "exit 0 · 0.2 s · 3 lines")
        #expect(rows[2].meta(now: t0.addingTimeInterval(24)) == "Running · 24 s", "counted at render, no timer")
        #expect(rows[0].tail(1) == ["error: boom"])
        #expect(ShellLog.alarming("HookRoutingTests.swift:212: Expectation failed:") && ShellLog.alarming("** TEST FAILED **"))
        #expect(!ShellLog.alarming("Test Case 'x' passed"))
        let job = ShellLog.fixJob(rows[0])
        #expect(job.contains("`xcodebuild` failed (exit 65)") && job.contains("error: boom"))
    }

    @Test func limitMetersSayTheirPercentAndResetApart() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let meters = SessionMeters.meters(contextUsed: 76_000, contextWindow: 200_000,
                                          limits: [RateLimitWindow(kind: "five_hour", percentUsed: 62, resetsAt: now.addingTimeInterval(60)),
                                                   RateLimitWindow(kind: "seven_day", percentUsed: 18, resetsAt: nil)], now: now)
        #expect(meters[0].percent == 38 && meters[0].resets == nil)
        #expect(meters[1].percent == 62 && meters[1].resets?.hasPrefix("resets ") == true)
        #expect(meters[2].resets == nil)
    }
}
