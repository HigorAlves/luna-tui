import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The slash menu: when it opens, what it lists, what a pick inserts.
struct CommandPaletteTests {
    private let commands = [AgentCommand(name: "orc:plan", description: "Plan a feature", isSkill: true),
                            AgentCommand(name: "orc:status", description: "Show sessions", isSkill: true),
                            AgentCommand(name: "compact", description: "Compact the context", isSkill: false),
                            AgentCommand(name: "graphify", description: "Code graph", isSkill: true)]

    @Test func theTriggerIsASlashAtTheStartOfALine() {
        #expect(CommandPalette.query(in: "/") == "")
        #expect(CommandPalette.query(in: "/orc") == "orc")
        #expect(CommandPalette.query(in: "fix this\n/gra") == "gra")
        #expect(CommandPalette.query(in: "/orc:plan the thing") == nil, "a space closes it")
        #expect(CommandPalette.query(in: "a/b") == nil)
        #expect(CommandPalette.query(in: "") == nil)
    }

    @Test func prefixMatchesComeFirstThenSubstrings() {
        #expect(CommandPalette.filter(commands, query: "orc").map(\.name) == ["orc:plan", "orc:status"])
        #expect(CommandPalette.filter(commands, query: "pl").map(\.name) == ["orc:plan"])
        #expect(CommandPalette.filter(commands, query: "").map(\.name) == ["compact", "graphify", "orc:plan", "orc:status"])
        #expect(CommandPalette.filter(Array(repeating: commands[0], count: 20), query: "").count == CommandPalette.maxRows)
        #expect(CommandPalette.filter(commands, query: "zzz").isEmpty)
    }

    @Test func pickingInsertsTheCommandInPlace() {
        #expect(CommandPalette.insert("orc:plan", into: "/or") == "/orc:plan ")
        #expect(CommandPalette.insert("graphify", into: "fix this\n/gra") == "fix this\n/graphify ")
    }

    /// `@` opens mid-line after a space, for attachments.
    @Test func anAtSignMentionsAnAttachment() {
        #expect(CommandPalette.query(in: "look at @scr", trigger: "@") == "scr")
        #expect(CommandPalette.query(in: "@", trigger: "@") == "")
        #expect(CommandPalette.query(in: "mail@x", trigger: "@") == nil, "an address is not a mention")
        #expect(CommandPalette.query(in: "look at @screen.png now", trigger: "@") == nil)
        #expect(CommandPalette.insert("screen.png", into: "look at @scr", trigger: "@") == "look at @screen.png ")
    }

    @Test func theTypedPrefixIsSetApart() {
        #expect(CommandPalette.highlighted("orc:plan", query: "orc") == (match: "orc", rest: ":plan"))
        #expect(CommandPalette.highlighted("orc:plan", query: "") == (match: "", rest: "orc:plan"))
        #expect(CommandPalette.highlighted("graphify", query: "phi") == (match: "", rest: "graphify"), "a substring match is not a prefix")
    }

    @Test func claudeListsItsCommandsFromInitialize() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: nil)
        let answer: [String: Any] = ["type": "control_response", "response": [
            "subtype": "success", "request_id": ClaudeFrames.initId, "response": ["commands": [
                ["name": "compact", "description": "Clear history, keep a summary"],
                ["name": "graphify", "description": "Build a graph"]]]]]
        guard case .catalog(_, let described) = try #require(try p.receive(answer).events.first) else { Issue.record("no catalog"); return }
        #expect(described.map(\.description) == ["Clear history, keep a summary", "Build a graph"])
        let initLine: [String: Any] = ["type": "system", "subtype": "init", "session_id": "s", "skills": ["graphify"]]
        let events = try p.receive(initLine).events
        #expect(events.first == .started(sessionId: "s"))
        #expect(events.last == .catalog(models: [], commands: [
            AgentCommand(name: "compact", description: "Clear history, keep a summary", isSkill: false),
            AgentCommand(name: "graphify", description: "Build a graph", isSkill: true)]), "init marks the skills")
        let bare: [String: Any] = ["type": "system", "subtype": "init", "session_id": "s"]
        let said = try p.receive(bare).events
        #expect(said.first == .started(sessionId: "s"))
        #expect(!said.contains { if case .catalog = $0 { true } else { false } }, "no list, no catalog")
    }

    /// Its own height: ten rows before it scrolls, never squeezed by the composer under it.
    @Test func theListIsTallEnoughToRead() {
        #expect(CommandPalette.listHeight(rows: 3) == 3 * (CommandPalette.rowHeight + 1) + 12)
        #expect(CommandPalette.listHeight(rows: 40) == CommandPalette.listHeight(rows: CommandPalette.visibleRows))
        #expect(CommandPalette.listHeight(rows: 40) > 300)
        #expect(CommandPalette.listHeight(rows: 0) > 0, "room for its empty line")
    }
}
