import Testing
import LunaDesign
import Foundation
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The thread's decisions: how messages fold into turns, what the turn
/// line and the tool rows say, which files a turn changed.
struct AgentThreadTests {
    private let run = ToolRecord(id: "1", kind: .command, label: "Run · ls", detail: "ls", output: "a\nb", finished: true)
    private let edit = ToolRecord(id: "2", kind: .edit, label: "Edit · a.swift", detail: "/w/a.swift", diff: Diff.lines(old: "x\ny", new: "x\nz\nw"), finished: true)

    @Test func messagesSplitIntoTurnsAtEachPrompt() {
        let m = [AgentMessage(role: .user, text: "one"), AgentMessage(role: .assistant, text: "Looking."),
                 AgentMessage(role: .tool, text: run.label, tool: run), AgentMessage(role: .assistant, text: "A"),
                 AgentMessage(role: .user, text: "two"), AgentMessage(role: .assistant, text: "B")]
        let turns = Turn.split(m)
        #expect(turns.count == 2)
        #expect(turns[0].prompt?.text == "one" && turns[0].tools.map(\.id) == ["1"] && turns[0].answer?.text == "A")
        #expect(turns[0].notes.map(\.text) == ["Looking."], "text before the final answer is a note inside the turn")
        #expect(turns[1].prompt?.text == "two" && turns[1].tools.isEmpty && turns[1].answer?.text == "B")
        #expect(Turn.split([]).isEmpty)
        #expect(Turn.split([AgentMessage(role: .assistant, text: "hello")]).first?.prompt == nil, "a turn with no prompt still shows")
    }

    @Test func theTurnLineCountsWhatHappenedByKind() {
        let read = ToolRecord(id: "4", kind: .read, label: "Read · R.md", detail: "/R.md", finished: true)
        let tools = [run, edit, read, read]
        #expect(TurnLine.text(tools: tools, summary: TurnSummary(costUSD: 0.5, durationMs: 9400, model: nil)) == "Worked 9 s · 1 file · 1 command · 2 reads")
        #expect(TurnLine.text(tools: [], summary: nil) == nil)
        #expect(TurnLine.text(tools: [run, edit], summary: TurnSummary(durationMs: 400)) == "Worked 0.4 s · 1 file · 1 command")
        #expect(TurnLine.text(tools: [run, edit], summary: nil) == "Working · 1 file · 1 command")
        #expect(TurnLine.text(tools: [run, run], summary: TurnSummary(durationMs: 61_000)) == "Worked 1 m 1 s · 2 commands")
        let search = ToolRecord(id: "7", kind: .other, label: "Web search · swift", detail: "swift")
        #expect(TurnLine.text(tools: [search], summary: nil) == "Working · 1 other")
    }

    @Test func toolRowsSummariseTheirChange() {
        #expect(ToolRow.summary(edit) == "Edit · a.swift  +2 −1")
        #expect(ToolRow.summary(run) == "Run · ls  2 lines")
        let failed = ToolRecord(id: "3", kind: .command, label: "Run · npm test", detail: "npm test", output: "boom", isError: true, finished: true)
        #expect(ToolRow.summary(failed) == "Run · npm test  failed")
        var coded = failed
        coded.exitCode = 65
        #expect(ToolRow.summary(coded) == "Run · npm test  exit 65", "a failure says its exit code when the agent gave one")
        #expect(ToolRow.summary(ToolRecord(id: "4", kind: .read, label: "Read · R.md", detail: "/R.md")) == "Read · R.md")
        #expect(ToolRow.summary(ToolRecord(id: "5", kind: .command, label: "Run · sleep 9", detail: "sleep 9")) == "Run · sleep 9", "no count until it finished")
        #expect(ToolRow.parts("Run · npm test") == ("Run", "npm test") )
        #expect(ToolRow.parts("Bash") == ("Bash", ""))
    }

    @Test func aRowSaysHowLongItRanFromASecond() {
        let start = Date(timeIntervalSince1970: 1000)
        var r = run
        #expect(ToolRow.duration(r) == nil, "no times, no duration")
        r.startedAt = start; r.endedAt = start.addingTimeInterval(0.4)
        #expect(ToolRow.duration(r) == nil, "under a second says nothing")
        r.endedAt = start.addingTimeInterval(4.2)
        #expect(ToolRow.duration(r) == "4 s")
        r.endedAt = start.addingTimeInterval(72)
        #expect(ToolRow.duration(r) == "1 m 12 s")
    }

    /// Claude Code writes a failed command's status at the head of its output.
    @Test func theExitCodeIsReadOffClaudesOutput() {
        #expect(ToolRecord.exitCode(inOutput: "Exit code 65\n** TEST FAILED **") == 65)
        #expect(ToolRecord.exitCode(inOutput: "Error: Exit code 1\nboom") == 1)
        #expect(ToolRecord.exitCode(inOutput: "permission denied") == nil)
        #expect(ToolRecord.exitCode(inOutput: "") == nil)
    }

    @Test func theChangedLineSumsTheFilesAndSplitsFiveBlocks() {
        let files = [ChangedFiles.File(path: "/a", added: 32, removed: 8), ChangedFiles.File(path: "/b", added: 13, removed: 4)]
        #expect(ChangedFiles.line(files) == ("2 files changed", 45, 12))
        #expect(ChangedFiles.line([files[0]]).title == "1 file changed")
        #expect(ChangedFiles.blocks(added: 45, removed: 12) == (4, 1))
        #expect(ChangedFiles.blocks(added: 10, removed: 0) == (5, 0))
        #expect(ChangedFiles.blocks(added: 0, removed: 3) == (0, 5))
        #expect(ChangedFiles.blocks(added: 100, removed: 1) == (4, 1), "a removal always shows")
        #expect(ChangedFiles.blocks(added: 0, removed: 0) == (0, 0))
    }

    @Test func theHeaderNamesThePlaceAndHowFullTheContextIs() {
        #expect(AgentsView.place(folder: "luna-notch", branch: "fix/hook-state", pullRequest: 29) == "luna-notch · fix/hook-state · PR #29")
        #expect(AgentsView.place(folder: "luna-notch", branch: nil, pullRequest: nil) == "luna-notch")
        #expect(AgentsView.contextFraction(used: 76_000, window: 200_000) == 0.38)
        #expect(AgentsView.contextFraction(used: 300, window: nil) == nil)
        #expect(AgentsView.contextFraction(used: 500, window: 400) == 1)
    }

    @Test func changedFilesAreCollectedPerPath() {
        let again = ToolRecord(id: "5", kind: .edit, label: "Edit · a.swift", detail: "/w/a.swift", diff: Diff.lines(old: "z", new: "q"), finished: true)
        let other = ToolRecord(id: "6", kind: .edit, label: "Write · b.swift", detail: "/w/b.swift", diff: Diff.lines(old: "", new: "one"), finished: true)
        let files = ChangedFiles.collect([run, edit, again, other])
        #expect(files.map(\.path) == ["/w/a.swift", "/w/b.swift"])
        #expect(files[0].added == 3 && files[0].removed == 2)
        #expect(files[0].name == "a.swift" && files[0].folder == "w")
        #expect(files[1].added == 1 && files[1].removed == 0)
    }

    /// The turn line as the study draws it: the time bare, each count with its glyph.
    @Test func theTurnLineCarriesAGlyphPerCount() {
        let read = ToolRecord(id: "4", kind: .read, label: "Read · R.md", detail: "/R.md", finished: true)
        let search = ToolRecord(id: "7", kind: .other, label: "Web search · swift", detail: "swift")
        let parts = TurnLine.parts(tools: [run, edit, read, search], summary: TurnSummary(durationMs: 72_000))
        #expect(parts == [TurnLine.Part(symbol: nil, text: "Worked 1 m 12 s"),
                          TurnLine.Part(symbol: "pencil", text: "1 file"),
                          TurnLine.Part(symbol: "terminal", text: "1 command"),
                          TurnLine.Part(symbol: "doc", text: "1 read"),
                          TurnLine.Part(symbol: "wrench", text: "1 other")])
        #expect(TurnLine.parts(tools: [], summary: nil).isEmpty)
    }

    @Test func aFailedRowIsACrossedCircleWhateverRan() {
        #expect(ToolRow.symbol(run) == "terminal")
        #expect(ToolRow.symbol(edit) == "pencil")
        #expect(ToolRow.symbol(ToolRecord(id: "4", kind: .read, label: "Read · R.md", detail: "/R.md")) == "doc")
        var failed = run
        failed.isError = true
        #expect(ToolRow.symbol(failed) == "xmark.circle")
    }

    /// The pill's words are its colour, darker on a light page and lighter on a dark one.
    @Test func theStatusPillInksItsLabelInAShadeOfTheState() {
        let state = RGB(hex: BotState.working.hex)
        let light = StatusPill.ink(hex: BotState.working.hex, dark: false)
        let dark = StatusPill.ink(hex: BotState.working.hex, dark: true)
        #expect(light.luminance < state.luminance && dark.luminance > state.luminance)
        #expect(StatusPill.ink(hex: "#50ABFB", dark: false).hex == "#2E6392", "near the study's #1F5E99 on #50ABFB")
    }

    @Test func theRingWarnsPastEightyPercentAndTheLimitSaysUntilWhen() {
        #expect(!WindowContextRing.warns(0.79) && WindowContextRing.warns(0.8))
        #expect(SessionHeader.limitLabel(until: nil) == "Limited")
        let reset = Date(timeIntervalSince1970: 0)
        #expect(SessionHeader.limitLabel(until: reset) == "Limited until \(reset.formatted(date: .omitted, time: .shortened))")
        #expect(WindowChrome.bandHeight == 56, "the header, the board's band and the inspector's tabs line up")
    }

    /// A click in the thread focuses it (its keys, Session tools) unless it put the cursor in a field: the question card's
    /// Something else, a reply box. Else the thread took the keys back from the field as the tap ended.
    @Test func aClickIntoAFieldKeepsTheCursorThere() {
        #expect(AgentThreadView.focusesThread(sessionTools: true, typing: false))
        #expect(!AgentThreadView.focusesThread(sessionTools: true, typing: true), "the field keeps it")
        #expect(!AgentThreadView.focusesThread(sessionTools: false, typing: false), "without Session tools the thread takes none")
    }
}
