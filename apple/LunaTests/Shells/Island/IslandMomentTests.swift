import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Approval, error and finished (docs/design/island/island-redesign.html, "Moments").
@Suite
struct MomentTextTests {

    /// "Open terminal" raised the first terminal it found on Finished, and
    /// the session's own on Error. Both now raise the session's own.
    @Test func theSessionsOwnTerminalWins() {
        #expect(TerminalOpener.target(own: "com.mitchellh.ghostty",
                                      running: ["com.apple.Terminal", "com.mitchellh.ghostty"]) == "com.mitchellh.ghostty")
    }

    @Test func otherwiseARunningTerminal() {
        #expect(TerminalOpener.target(own: "com.googlecode.iterm2", running: ["com.apple.Terminal"]) == "com.apple.Terminal")
        #expect(TerminalOpener.target(own: nil, running: ["com.foo.bar", "net.kovidgoyal.kitty"]) == "net.kovidgoyal.kitty")
        #expect(TerminalOpener.target(own: nil, running: []) == nil, "nothing running: open Terminal.app")
    }

    /// The title used to be the last step, often "⚠ failed" itself.
    @Test func theErrorIsTitledByTheStepThatFailed() {
        #expect(ErrorTitle.from(steps: ["Read a.swift", "Bash · npm test", "⚠ failed"]) == "Bash · npm test")
        #expect(ErrorTitle.from(steps: ["Edit SPEC.md"]) == "Edit SPEC.md")
        #expect(ErrorTitle.from(steps: []) == "Something went wrong.")
        #expect(ErrorTitle.from(steps: ["⚠ failed"]) == "Something went wrong.")
    }

    @Test(arguments: [(42, "42 s"), (360, "6 min"), (3900, "1 h 5 min"), (7200, "2 h")])
    func howLongATurnRan(_ seconds: Int, _ text: String) {
        #expect(TurnDuration.text(seconds: seconds) == text)
    }
}

@MainActor
@Suite(.serialized, .tags(.ui))
struct TurnLengthTests {
    @Test func aTurnRemembersHowLongItRan() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        let p: [String: Any] = ["hook_event_name": "UserPromptSubmit", "session_id": "len", "cwd": "/tmp/len",
                                "term_program": "ghostty", "prompt": "go"]
        HookServer.shared.processEvent(name: "UserPromptSubmit", payload: p)
        let id = HookServer.taskId(forSession: "len")
        if let i = IslandState.shared.tasks.firstIndex(where: { $0.id == id }) {
            IslandState.shared.tasks[i].turnStartedAt = Date().addingTimeInterval(-360)
        }
        HookServer.shared.processEvent(name: "StopFailure", payload: p)
        #expect(IslandState.shared.tasks.first { $0.id == id }?.lastTurnSeconds == 360)
    }
}
