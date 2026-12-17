import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A session's name: yours once you name it, Claude Code's own until then,
/// the first prompt before Claude Code has one. Claude Code keeps both in the
/// session's transcript (`ai-title`, `custom-title`), so `claude --resume`
/// and Luna show the same name.
struct SessionNameTests {
    @Test func aNameIsTrimmedAndCapped() {
        #expect(SessionName.clean("  Timeout for paused hooks  ") == "Timeout for paused hooks")
        #expect(SessionName.clean("   ") == nil, "an empty name is no name: the auto name comes back")
        #expect(SessionName.clean(String(repeating: "x", count: 100))?.count == SessionName.limit)
        #expect(SessionName.limit == 80)
    }

    @Test func theTranscriptsNamesAreItsLatest() {
        let transcript = """
        {"type":"user","message":{"role":"user","content":"hi"}}
        {"type":"ai-title","aiTitle":"Tighten the hook state","sessionId":"s"}
        {"type":"custom-title","customTitle":"Old name","sessionId":"s"}
        {"type":"ai-title","aiTitle":"Let held hooks go on terminal answer","sessionId":"s"}
        {"type":"custom-title","customTitle":"Timeout for paused hooks","sessionId":"s"}
        not json
        """
        let names = SessionName.names(inTranscript: transcript)
        #expect(names.ai == "Let held hooks go on terminal answer")
        #expect(names.custom == "Timeout for paused hooks")
        #expect(SessionName.names(inTranscript: "").ai == nil)
    }

    @Test func theLineWrittenIsWhatRenameWrites() throws {
        let line = SessionName.titleLine("Timeout \"for\" hooks", sessionId: "abc")
        #expect(line.hasSuffix("\n") && !line.dropLast().contains("\n"))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
        #expect(json == ["type": "custom-title", "customTitle": "Timeout \"for\" hooks", "sessionId": "abc"])
        #expect(SessionName.names(inTranscript: line).custom == "Timeout \"for\" hooks", "it reads back")
    }

    @Test func anOldNameStillFindsTheSessionForAWeek() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = [SessionName.Previous(name: "Tighten the hook state", at: now.addingTimeInterval(-3 * 86_400)),
                   SessionName.Previous(name: "Ancient", at: now.addingTimeInterval(-8 * 86_400))]
        #expect(SessionName.aliases(old, now: now) == ["Tighten the hook state"])
    }
}

/// One name everywhere it shows: the sidebar's rows, the notch, Search.
struct SessionNameRowsTests {
    private let terminal = AgentTask(id: "claude_t1", name: "luna-notch", color: "#fff", state: .working,
                                     steps: ["Edit · a.swift"], source: .claudeCode)

    @Test func aTerminalRowShowsItsSessionsName() {
        let plain = SessionGroups.make(own: [], terminal: [terminal]).first?.rows.first
        #expect(plain?.title == "Edit · a.swift", "no name yet: its last step, as before")
        let named = SessionGroups.make(own: [], terminal: [terminal], names: ["t1": .init(ai: "Tighten the hook state", custom: nil)])
        #expect(named.first?.rows.first?.title == "Tighten the hook state")
        let renamed = SessionGroups.make(own: [], terminal: [terminal], names: ["t1": .init(ai: "Tighten", custom: "Timeout for paused hooks")])
        #expect(renamed.first?.rows.first?.title == "Timeout for paused hooks", "the user's name over Claude Code's")
    }

    @Test func searchFindsASessionByAnOldName() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Timeout for paused hooks")
        s.previousTitles = [SessionName.Previous(name: "Tighten the hook state", at: Date())]
        let groups = SessionGroups.make(own: [s], terminal: [])
        #expect(AgentSidebar.filter(groups: groups, query: "tighten").first?.rows.count == 1)
        #expect(AgentSidebar.filter(groups: groups, query: "nothing").isEmpty)
    }

    @Test func theNotchShowsATerminalSessionsName() {
        let s = NotchSessions.session(task: terminal, board: [:], branches: [:], dismissed: [:],
                                      names: ["t1": .init(ai: "Tighten the hook state", custom: nil)])
        #expect(s.title == "Tighten the hook state")
        #expect(NotchSessions.session(task: terminal, board: [:], branches: [:], dismissed: [:]).title == "luna-notch")
    }
}

/// The Session tab says whose the name is.
struct SessionNameOriginTests {
    @Test func theNameRowSaysWhoNamedIt() {
        #expect(SessionName.origin(renamed: true, auto: "Tighten the hook state", title: "Timeout for paused hooks")
                == "Named by you · was “Tighten the hook state”")
        #expect(SessionName.origin(renamed: true, auto: nil, title: "Timeout") == "Named by you")
        #expect(SessionName.origin(renamed: true, auto: "Timeout", title: "Timeout") == "Named by you")
        #expect(SessionName.origin(renamed: false, auto: "Tighten", title: "Tighten") == nil, "an auto name wears AUTO instead")
    }
}
