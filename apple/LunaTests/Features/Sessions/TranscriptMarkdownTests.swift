import Testing
import Foundation
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Save as Markdown, Copy as Markdown (Labs: Session tools): a session's
/// conversation as a file of your own, with what to include.
@Suite struct TranscriptMarkdownTests {
    private func session() -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Tighten the hook state")
        var edit = ToolRecord(id: "t1", kind: .edit, label: "Edit · HookServer.swift", detail: "Luna/Services/HookServer.swift", finished: true)
        edit.diff = [DiffLine(mark: .removed, text: "let old = 1"), DiffLine(mark: .added, text: "let new = 2"), DiffLine(mark: .same, text: "}")]
        let run = ToolRecord(id: "t2", kind: .command, label: "Run · swift test", detail: "swift test", output: "ok", finished: true)
        s.messages = [
            AgentMessage(role: .user, text: "Why does the card stay?"),
            AgentMessage(role: .thought, text: "The hook releases late."),
            AgentMessage(role: .tool, text: "Edit", tool: edit),
            AgentMessage(role: .tool, text: "Run", tool: run),
            AgentMessage(role: .assistant, text: "A PostToolUse cancels the card now."),
            AgentMessage(role: .marker, text: "Model changed to Opus"),
            AgentMessage(role: .user, text: "And the terminal?"),
            AgentMessage(role: .assistant, text: "It hears it too."),
            AgentMessage(role: .user, text: "Thanks"),
            AgentMessage(role: .assistant, text: "Any time."),
        ]
        return s
    }

    @Test func everyTurnWithItsToolsOneLineEach() {
        let md = TranscriptMarkdown.markdown(session(), options: .init())
        #expect(md.hasPrefix("# Tighten the hook state\n"))
        #expect(md.contains("## You · #M1\n\nWhy does the card stay?"))
        #expect(md.contains("## Claude Code\n\n"))
        #expect(md.contains("- Edit · HookServer.swift\n"))
        #expect(md.contains("- Run · swift test\n"))
        #expect(!md.contains("\nok\n"), "a tool's output is not the conversation")
        #expect(md.contains("## You · #M3\n\nThanks"))
        #expect(!md.contains("The hook releases late."), "thinking only when asked")
        #expect(!md.contains("Model changed"), "the window's markers are not the conversation")
    }

    @Test func diffsAreFencedAsDiff() {
        let md = TranscriptMarkdown.markdown(session(), options: .init())
        #expect(md.contains("```diff\n-let old = 1\n+let new = 2\n }\n```"))
        let none = TranscriptMarkdown.markdown(session(), options: .init(diffs: false))
        #expect(!none.contains("```diff") && none.contains("- Edit · HookServer.swift"))
    }

    @Test func toolsAndThinkingAreOptional() {
        let md = TranscriptMarkdown.markdown(session(), options: .init(tools: false, thinking: true))
        #expect(!md.contains("- Run · swift test"))
        #expect(!md.contains("```diff"), "no tool rows, no diffs")
        #expect(md.contains("> The hook releases late."))
    }

    @Test func allLastNOrFromAMessage() {
        let s = session()
        #expect(TranscriptMarkdown.turns(s.messages).count == 3)
        let last = TranscriptMarkdown.markdown(s, options: .init(turns: .last(1)))
        #expect(last.contains("Thanks") && !last.contains("And the terminal?"))
        let from = TranscriptMarkdown.markdown(s, options: .init(turns: .from(s.messages[6].id)))
        #expect(from.contains("And the terminal?") && from.contains("Thanks") && !from.contains("Why does the card stay?"))
        #expect(from.contains("## You · #M2"), "numbers stay the session's own")
        let fromReply = TranscriptMarkdown.markdown(s, options: .init(turns: .from(s.messages[7].id)))
        #expect(fromReply.contains("And the terminal?"), "from a reply: its turn")
    }

    @Test func theFilenameComesFromTheTitle() {
        #expect(TranscriptMarkdown.filename("Tighten the hook state") == "tighten-the-hook-state.md")
        #expect(TranscriptMarkdown.filename("Fix: PR #29 / CI!") == "fix-pr-29-ci.md")
        #expect(TranscriptMarkdown.filename("   ") == "session.md")
        #expect(TranscriptMarkdown.filename(String(repeating: "a", count: 200)).count <= 83)
    }

    @Test func turnsCountForTheSheet() {
        #expect(TranscriptMarkdown.turnCount(session().messages) == 3)
    }

    /// Its own window is an NSWindow in the Dock while open, and never in the test host.
    @Test(.tags(.ui)) @MainActor func itsOwnWindowIsInTheDockWhileOpen() throws {
        let code = try Self.code("SessionWindow.swift")
        // The window tells the Dock presence both ends.
        #expect(code.contains { $0.contains("dock.opened(") } && code.contains { $0.contains("dock.closed(") })
        #expect(code.contains { $0.contains("func windowWillClose") } && code.contains { $0.contains("HookServer.isTestHost") })
        SessionWindows.shared.open(UUID(), title: "t")
        #expect(NSApp.windows.allSatisfy { $0.title != "t" }, "no window in the test host")
    }

    /// The file goes only where the save panel says.
    @Test func theSaveGoesWhereThePanelSays() throws {
        let code = try Self.code("ExportSheet.swift")
        #expect(code.contains { $0.contains("NSSavePanel()") } && code.contains { $0.contains("panel.url") })
        #expect(!code.contains { $0.contains("FileManager.default.createFile") || $0.contains("cwd") })
    }

    /// One source file's lines, comment-only lines left out.
    private static func code(_ file: String) throws -> [String] {
        try String(contentsOfFile: LunaSources.path(file), encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    }
}
