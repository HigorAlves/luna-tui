import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// What a session did while you were away, from the messages it holds.
struct AwaySummaryTests {
    private func tool(_ kind: ToolRecord.Kind, _ detail: String, exit: Int? = nil, write: DocWrite? = nil) -> AgentMessage {
        var t = ToolRecord(id: UUID().uuidString, kind: kind, label: detail, detail: detail, finished: true)
        t.exitCode = exit
        t.write = write
        return AgentMessage(role: .tool, text: "", tool: t)
    }

    @Test func itCountsTurnsFilesTestsAndPlansFromTheFirstUnseenTurn() throws {
        let seen = AgentMessage(role: .user, text: "earlier")
        let start = AgentMessage(role: .user, text: "fix it")
        let messages = [
            seen, tool(.edit, "/a/Old.swift"), AgentMessage(role: .assistant, text: "Done before."),
            start,
            tool(.edit, "/a/HookServer.swift"), tool(.edit, "/a/HookServer.swift"), tool(.edit, "/b/register.js"),
            tool(.command, "xcodebuild test -only-testing:HookRoutingTests", exit: 65),
            AgentMessage(role: .assistant, text: "One test fails; fixing.\nMore."),
            AgentMessage(role: .user, text: "go on"),
            tool(.command, "xcodebuild test -only-testing:HookRoutingTests", exit: 0),
            tool(.other, "ExitPlanMode", write: .plan("# Plan")),
            AgentMessage(role: .assistant, text: "All green."),
        ]
        let s = try #require(AwaySummary.make(messages, from: start.id, waiting: "Wants to run a command", counts: { _ in (3, 1) }))
        #expect(s.turns == 2)
        #expect(s.files.map(\.name) == ["HookServer.swift", "register.js"], "the turn before is not counted")
        #expect(s.files[0].added == 6 && s.files[0].removed == 2)
        #expect(s.tests.count == 2 && s.testsPassed == true, "a test fixed later counts as passed")
        #expect(s.plans == 1)
        #expect(s.lastWords == "All green.")
        #expect(s.waiting == "Wants to run a command")
        #expect(s.headline == "2 turns · 2 files +9 −3 · tests passed · 1 plan written")
    }

    @Test func aFailingTestLastIsFailing() throws {
        let start = AgentMessage(role: .user, text: "go")
        let s = try #require(AwaySummary.make([start, tool(.command, "swift test", exit: 1)], from: start.id, waiting: nil))
        #expect(s.testsPassed == false)
        #expect(s.headline == "1 turn · tests failing")
    }

    @Test func testCommandsAreRecognised() {
        #expect(AwaySummary.isTest("npm test"))
        #expect(AwaySummary.isTest("pnpm vitest run"))
        #expect(AwaySummary.isTest("claude plugin test plugin/luna"))
        #expect(!AwaySummary.isTest("git status"))
        #expect(!AwaySummary.isTest("cat testing.md"))
    }

    @Test func nothingUnseenIsNoSummary() {
        #expect(AwaySummary.make([AgentMessage(role: .user, text: "x")], from: UUID(), waiting: nil) == nil)
    }
}
