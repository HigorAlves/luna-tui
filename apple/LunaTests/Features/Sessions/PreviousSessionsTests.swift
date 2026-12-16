import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Previous sessions (Labs: Session tools): Close keeps a session, with
/// Restore, for as long as Settings → Sessions says; Delete for good asks
/// first. With the flag off, Close deletes as it always did.
@Suite @MainActor struct PreviousSessionsTests {
    private func archive() throws -> SessionArchive {
        let schema = Schema(versionedSchema: LunaSchemaCurrent.self)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        return SessionArchive(context: ModelContext(container))
    }

    private func defaults() -> UserDefaults {
        let name = "PreviousSessionsTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func idle(_ title: String, folder: String = "/w/luna") -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: folder), title: title, agentSessionId: "s-\(title)")
        s.status = .idle
        s.messages = [AgentMessage(role: .user, text: "hello \(title)")]
        return s
    }

    @Test func closeSetsClosedAtInsteadOfDeleting() throws {
        let kept = try archive()
        let store = AgentSessionStore(archive: kept, keepsClosed: { true })
        let s = idle("hooks")
        store.preview(s)
        store.close(s.id)
        #expect(store.sessions.isEmpty, "it leaves the open list")
        #expect(store.previous.map(\.id) == [s.id])
        #expect(store.previous.first?.closedAt != nil)
        kept.flush()
        let saved = kept.load()
        #expect(saved.count == 1 && saved.first?.closedAt != nil, "kept, marked closed")

        // A relaunch: open sessions come back open, closed ones in Previous.
        let again = AgentSessionStore(archive: kept, keepsClosed: { true })
        #expect(again.sessions.isEmpty)
        #expect(again.previous.map(\.id) == [s.id])
    }

    @Test func withTheFlagOffCloseDeletesAsToday() throws {
        let kept = try archive()
        let store = AgentSessionStore(archive: kept, keepsClosed: { false })
        let s = idle("hooks")
        store.preview(s)
        store.close(s.id)
        kept.flush()
        #expect(store.previous.isEmpty)
        #expect(kept.load().isEmpty)
    }

    @Test func aPreviousSessionStaysKeptWhileTheFlagIsOff() throws {
        let kept = try archive()
        let on = AgentSessionStore(archive: kept, keepsClosed: { true })
        let s = idle("old")
        on.preview(s)
        on.close(s.id)
        kept.flush()
        let off = AgentSessionStore(archive: kept, keepsClosed: { false })
        #expect(off.sessions.isEmpty, "a closed session never comes back as open")
        #expect(kept.load().count == 1, "its data stays")
    }

    @Test func restoreClearsClosedAt() throws {
        let kept = try archive()
        let store = AgentSessionStore(archive: kept, keepsClosed: { true })
        var s = idle("restore me")
        s.mode = "acceptEdits"; s.chosenModel = "opus"
        store.preview(s)
        store.close(s.id)
        #expect(store.restore(s.id))
        #expect(store.previous.isEmpty)
        let back = try #require(store.sessions.first)
        #expect(back.id == s.id && back.mode == "acceptEdits" && back.chosenModel == "opus" && back.cwd.path == "/w/luna")
        #expect(back.agentSessionId == "s-restore me", "its next message resumes it")
        kept.flush()
        #expect(kept.load().first?.closedAt == nil)
        #expect(!store.restore(UUID()), "nothing to restore")
    }

    @Test func deleteForGoodRemovesIt() throws {
        let kept = try archive()
        let store = AgentSessionStore(archive: kept, keepsClosed: { true })
        let s = idle("gone")
        store.preview(s)
        store.close(s.id)
        store.deleteForGood(s.id)
        kept.flush()
        #expect(store.previous.isEmpty && kept.load().isEmpty)
    }

    @Test func clearHistoryClosesToPrevious() throws {
        let store = AgentSessionStore(archive: nil, keepsClosed: { true })
        let a = idle("a"), b = idle("b")
        var busy = idle("busy"); busy.status = .working
        store.preview(a); store.preview(b); store.preview(busy)
        #expect(store.clearHistory() == 2)
        #expect(store.sessions.map(\.id) == [busy.id])
        #expect(Set(store.previous.map(\.id)) == [a.id, b.id], "closed, not deleted")
    }

    @Test func terminalSessionsAreUntouched() {
        let store = AgentSessionStore(archive: nil, keepsClosed: { true })
        let s = idle("mine")
        store.preview(s)
        store.clearHistory()
        var task = AgentTask(id: "claude_abc", name: "pandacode", color: "#fff", state: .idle, steps: [], source: .claudeCode)
        task.sessionCwd = "/w/pandacode"
        let groups = SessionGroups.make(own: store.sessions, terminal: [task])
        #expect(groups.flatMap(\.rows).map(\.id) == ["claude_abc"], "the terminal's row stays; the closed one is gone")
    }

    // MARK: - Kept how long

    @Test func keptThirtyDaysUnlessChosen() {
        let d = defaults()
        #expect(SessionsSettings.previousKeepDays(in: d) == 30)
        for days in [7, 30, 90] {
            d.set(days, forKey: SessionsSettings.previousKeepKey)
            #expect(SessionsSettings.previousKeepDays(in: d) == days)
        }
        d.set(0, forKey: SessionsSettings.previousKeepKey)
        #expect(SessionsSettings.previousKeepDays(in: d) == nil, "forever")
        d.set(12, forKey: SessionsSettings.previousKeepKey)
        #expect(SessionsSettings.previousKeepDays(in: d) == 30, "a value the menu doesn't offer is the default")
        #expect(SessionsSettings.previousKeepDays(in: nil) == 30, "the test host reads nothing")
    }

    @Test func olderThanKeptIsExpired() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let fresh = (id: UUID(), closedAt: now - 3 * day), old = (id: UUID(), closedAt: now - 31 * day)
        #expect(PreviousSessions.expired([fresh, old], keepDays: 30, now: now) == [old.id])
        #expect(PreviousSessions.expired([fresh, old], keepDays: 7, now: now) == [old.id])
        #expect(PreviousSessions.expired([fresh, old], keepDays: 2, now: now).count == 2)
        #expect(PreviousSessions.expired([fresh, old], keepDays: nil, now: now).isEmpty, "forever keeps all")
    }

    @Test func olderThanKeptIsPurgedAtLaunch() throws {
        let kept = try archive()
        let store = AgentSessionStore(archive: kept, keepsClosed: { true })
        let a = idle("fresh"), b = idle("old")
        store.preview(a); store.preview(b)
        store.close(a.id, at: Date())
        store.close(b.id, at: Date().addingTimeInterval(-40 * 86_400))
        kept.flush()
        let again = AgentSessionStore(archive: kept, keepsClosed: { true }, keepDays: { 30 })
        #expect(again.previous.map(\.id) == [a.id])
        kept.flush()
        #expect(kept.load().map(\.id) == [a.id], "deleted from the store too")
        // The flag off purges nothing: the data stays as it was.
        let c = idle("older")
        again.preview(c)
        again.close(c.id, at: Date().addingTimeInterval(-40 * 86_400))
        kept.flush()
        let off = AgentSessionStore(archive: kept, keepsClosed: { false }, keepDays: { 30 })
        kept.flush()
        #expect(Set(off.previous.map(\.id)) == [a.id, c.id])
        #expect(kept.load().count == 2)
    }

    // MARK: - Words

    @Test func theWordsOfPrevious() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12))!
        #expect(PreviousSessions.closedLine(now.addingTimeInterval(-3600), now: now, calendar: cal) == "closed today")
        #expect(PreviousSessions.closedLine(now.addingTimeInterval(-86_400), now: now, calendar: cal) == "closed yesterday")
        #expect(PreviousSessions.closedLine(cal.date(from: DateComponents(year: 2026, month: 11, day: 12))!, now: now, calendar: cal) == "closed 12 Nov")
        #expect(PreviousSessions.keptLine(count: 23, keepDays: 30) == "23 · kept 30 days")
        #expect(PreviousSessions.keptLine(count: 1, keepDays: nil) == "1 · kept until you delete it")
        #expect(PreviousSessions.keepLabel(7) == "7 days" && PreviousSessions.keepLabel(nil) == "Forever")
    }

    @Test func newestClosedFirst() throws {
        let store = AgentSessionStore(archive: nil, keepsClosed: { true })
        let a = idle("a"), b = idle("b")
        store.preview(a); store.preview(b)
        store.close(a.id, at: Date().addingTimeInterval(-60))
        store.close(b.id, at: Date())
        #expect(store.previous.map(\.id) == [b.id, a.id])
    }

    @Test func clearHistorySaysWhereTheyGo() {
        #expect(PreviousSessions.clearWords(count: 2, keeps: true).button == "Move to Previous")
        #expect(PreviousSessions.clearWords(count: 2, keeps: false).button == "Remove")
        #expect(PreviousSessions.clearWords(count: 1, keeps: true).title.contains("1 session "))
    }
}
