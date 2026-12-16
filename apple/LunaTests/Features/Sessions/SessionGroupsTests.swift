import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The sidebar's groups: sessions Luna runs and the terminal's, by folder.
struct SessionGroupsTests {
    private func own(_ folder: String, at: TimeInterval) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: folder))
        s.lastActivity = Date(timeIntervalSince1970: at)
        return s
    }
    private func terminal(_ folder: String, at: TimeInterval) -> AgentTask {
        AgentTask(id: "claude_x\(at)", name: URL(fileURLWithPath: folder).lastPathComponent, color: "#000", state: .idle,
                  steps: [], source: .claudeCode, sessionCwd: folder, lastActivity: Date(timeIntervalSince1970: at))
    }

    /// A headless session loads the mod too, so the notch reports it back as
    /// a terminal task; the sidebar lists it once, as Luna's own.
    @Test func aSessionLunaRunsIsNotListedAgainFromTheMod() {
        var mine = own("/w/luna", at: 10)
        mine.agentSessionId = "abc"
        var echo = terminal("/w/luna", at: 30)
        echo.id = HookServer.taskId(forSession: "abc")
        let groups = SessionGroups.make(own: [mine], terminal: [echo, terminal("/w/luna", at: 20)])
        #expect(groups.count == 1 && groups[0].rows.count == 2)
        #expect(groups[0].rows.map(\.isLunaRun) == [true, false])
    }

    @Test func sessionsInOneFolderShareAGroupNamedAfterIt() {
        let groups = SessionGroups.make(own: [own("/w/luna", at: 10)], terminal: [terminal("/w/luna", at: 20), terminal("/w/site", at: 5)],
                                        now: Date(timeIntervalSince1970: 140), branch: { $0 == "/w/luna" ? "main" : nil })
        #expect(groups.map(\.title) == ["luna", "site"])
        #expect(groups[0].branch == "main" && groups[1].branch == nil)
        #expect(groups[0].rows.count == 2)
        #expect(groups[0].rows.map(\.isLunaRun) == [true, false], "Luna's own first, then the terminal's")
        #expect(groups[0].rows[0].title == "luna" && groups[0].rows[0].subline == "Claude Code · Starting · 2 m")
        #expect(groups[0].rows[1].subline == "Terminal · Idle · 2 m")
        #expect(groups[0].rows[1].title == "Claude Code in the terminal", "no step yet: a name, not the folder again")
    }

    @Test func groupsSortByNewestActivity() {
        let groups = SessionGroups.make(own: [own("/a", at: 1), own("/b", at: 9)], terminal: [])
        #expect(groups.map(\.title) == ["b", "a"])
    }

    @Test func aTerminalSessionWithNoFolderGoesUnderItsName() {
        var t = terminal("/w/x", at: 1); t.sessionCwd = nil
        #expect(SessionGroups.make(own: [], terminal: [t]).first?.title == "x")
    }

    @Test func timesReadInMinutesThenHours() {
        let now = Date(timeIntervalSince1970: 10_000)
        let fresh = SessionGroups.make(own: [own("/a", at: 9_990)], terminal: [], now: now)
        #expect(fresh[0].rows[0].subline.hasSuffix("· now"))
        let old = SessionGroups.make(own: [own("/a", at: 10_000 - 2 * 3600)], terminal: [], now: now)
        #expect(old[0].rows[0].subline.hasSuffix("· 2 h"))
    }
}
