import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The two agents Luna can run, as the picker and the launcher know them.
struct AgentKindTests {
    @Test func eachKindNamesItsCLI() {
        #expect(AgentKind.claudeCode.tool == "claude")
        #expect(AgentKind.codex.tool == "codex")
        #expect(AgentKind.claudeCode.fallbacks.contains("/opt/homebrew/bin/claude"))
        #expect(AgentKind.codex.fallbacks.contains("/opt/homebrew/bin/codex"))
    }

    @Test func kindsReadForThePicker() {
        #expect(AgentKind.claudeCode.displayName == "Claude Code")
        #expect(AgentKind.codex.displayName == "Codex")
        #expect(AgentKind.apple.displayName == "Apple Intelligence")
        #expect(AgentKind.opencode.displayName == "OpenCode" && AgentKind.opencode.tool == "opencode")
        #expect(AgentKind.allCases.count == 4, "OpenCode, a session's engine once installed (Labs: Session tools)")
        #expect(AgentKind.clis == [.claudeCode, .codex], "the composer's harness switch lists the CLIs")
        #expect(ModelPicker.other(.apple) == .claudeCode)
    }

    /// Apple's runner starts no program: no command, no fallbacks, one model.
    @Test func appleHasNoCLI() {
        #expect(!AgentKind.apple.hasCLI && AgentKind.apple.tool.isEmpty && AgentKind.apple.fallbacks.isEmpty)
        #expect(AgentKind.apple.builtInModels.map(\.id) == ["default"])
        #expect(AgentSession(id: UUID(), kind: .apple, cwd: URL(fileURLWithPath: "/tmp")).mode == "default")
        #expect(HarnessEngine(AgentKind.apple) == .apple && HarnessChoice(agent: .apple) == .apple)
    }

    /// A run on Apple is kept as `apple`; a kind a newer Luna adds reads as
    /// Claude Code, as an older Luna reads `apple`: one value never loses the run.
    @Test func appleDecodesAndAnUnknownKindReadsAsTheDefault() throws {
        func run(_ kind: String) throws -> BoardRun {
            let json = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","kind":"\#(kind)","startedAt":0}"#
            return try JSONDecoder().decode(BoardRun.self, from: Data(json.utf8))
        }
        #expect(try run("apple").kind == .apple)
        #expect(try run("someFutureAgent").kind == .claudeCode)
        let encoded = try JSONEncoder().encode(BoardRun(id: UUID(), agentSessionId: "apple-1", kind: .apple, startedAt: Date()))
        #expect(String(decoding: encoded, as: UTF8.self).contains(#""kind":"apple""#))
    }

    /// Claude's list is fixed aliases; Codex's comes from the server, so it starts empty.
    @Test func claudeHasAliasesAndCodexAsksTheServer() {
        #expect(AgentKind.claudeCode.builtInModels.map(\.id) == ["default", "fable", "opus", "sonnet", "haiku"])
        #expect(AgentKind.claudeCode.builtInModels.first?.label == "Default")
        #expect(AgentKind.codex.builtInModels.isEmpty)
    }
}
