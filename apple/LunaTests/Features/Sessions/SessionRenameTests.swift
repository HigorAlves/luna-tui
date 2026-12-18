import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// A session Luna runs can be renamed: the name is the user's from then on
/// (the first prompt no longer titles it) and survives a relaunch.
@MainActor
@Suite(.tags(.process))
struct SessionRenameTests {
    private func archive() throws -> SessionArchive {
        let schema = Schema(versionedSchema: LunaSchemaCurrent.self)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        return SessionArchive(context: ModelContext(container))
    }

    @Test func aRenameIsKeptAndTheFirstPromptLeavesItAlone() async throws {
        let kept = try archive()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, archive: kept)
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"))
        store.rename(id, to: "  Hook timeout  ")
        #expect(store.sessions[0].title == "Hook timeout", "trimmed")
        try await store.send("Plan a timeout for paused hooks", to: id)
        #expect(store.sessions[0].title == "Hook timeout", "named by the user: the first prompt doesn't retitle it")
        store.rename(id, to: String(repeating: "x", count: 300))
        #expect(store.sessions[0].title.count == SessionName.limit)
        store.rename(id, to: "Paused hooks")
        kept.flush()
        let again = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, archive: kept)
        #expect(again.sessions.first { $0.id == id }?.title == "Paused hooks", "kept across a relaunch")
        #expect(again.sessions.first { $0.id == id }?.renamed == true)
        store.close(id); again.close(id)
    }

    @Test func withoutARenameTheFirstPromptStillTitlesIt() async throws {
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"))
        try await store.send("Plan a timeout\nfor paused hooks", to: id)
        #expect(store.sessions[0].title == "Plan a timeout")
        store.rename(UUID(), to: "Nobody")
        #expect(store.sessions[0].title == "Plan a timeout", "an unknown session renames nothing")
        store.close(id)
    }

    // MARK: - Auto names, undo, and Claude Code's transcript

    private func projects() throws -> (ClaudeTitles, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("titles-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("-w-luna-notch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (ClaudeTitles(projects: root), folder)
    }

    @Test func anEmptyNameBringsTheAutoNameBackAndUndoPutsItBack() async throws {
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"))
        try await store.send("Tighten the hook state\nmore", to: id)
        #expect(store.sessions[0].title == "Tighten the hook state" && !store.sessions[0].renamed)
        let undo = try #require(store.rename(id, to: "Timeout for paused hooks"))
        #expect(store.sessions[0].renamed && store.sessions[0].autoTitle == "Tighten the hook state")
        #expect(store.sessions[0].previousTitles.map(\.name) == ["Tighten the hook state"], "Search finds it by its old name")
        store.undo(undo)
        #expect(store.sessions[0].title == "Tighten the hook state" && !store.sessions[0].renamed)
        store.rename(id, to: "Timeout for paused hooks")
        store.rename(id, to: "  ")
        #expect(store.sessions[0].title == "Tighten the hook state" && !store.sessions[0].renamed, "empty: the auto name")
        store.close(id)
    }

    /// Named in Luna, the name goes to the transcript as `/rename` writes it;
    /// a `/rename` in the terminal, or Claude Code's own name, comes back at a turn's end.
    @Test func theNameGoesToClaudeCodeAndComesBack() async throws {
        let (titles, folder) = try projects()
        let file = folder.appendingPathComponent("s1.jsonl")
        try "{\"type\":\"user\"}\n".write(to: file, atomically: true, encoding: .utf8)
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, titles: titles)
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"))
        made[0].feed.yield(.started(sessionId: "s1"))
        try await store.send("Tighten the hook state", to: id)

        // Claude Code names it: shown while you haven't.
        try (try String(contentsOf: file, encoding: .utf8) + #"{"type":"ai-title","aiTitle":"Let held hooks go","sessionId":"s1"}"# + "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        made[0].feed.yield(.turnEnded(TurnSummary()))
        try await until { store.sessions[0].title == "Let held hooks go" }
        #expect(store.sessions[0].title == "Let held hooks go" && store.sessions[0].autoTitle == "Let held hooks go")

        store.rename(id, to: "Timeout for paused hooks")
        try await until { titles.names(sessionId: "s1").custom == "Timeout for paused hooks" }
        #expect(titles.names(sessionId: "s1").custom == "Timeout for paused hooks", "the resume picker shows it")

        // A /rename in the terminal comes back at the next turn's end.
        try (try String(contentsOf: file, encoding: .utf8) + SessionName.titleLine("From the terminal", sessionId: "s1"))
            .write(to: file, atomically: true, encoding: .utf8)
        made[0].feed.yield(.turnEnded(TurnSummary()))
        try await until { store.sessions[0].title == "From the terminal" }
        #expect(store.sessions[0].title == "From the terminal" && store.sessions[0].renamed)
        store.close(id)
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    /// A Codex session's name goes to its thread; a name Codex reports is taken.
    @Test func aCodexSessionIsNamedInCodexAndCodexsNameComesBack() async throws {
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f })
        let id = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/w/luna-notch"))
        made[0].feed.yield(.started(sessionId: "t1"))
        try await until { store.sessions[0].agentSessionId == "t1" }
        try await store.send("Tighten the hook state", to: id)
        store.rename(id, to: "Timeout for paused hooks")
        try await until { !made[0].names.isEmpty }
        #expect(made[0].names == ["Timeout for paused hooks"])
        made[0].feed.yield(.named("Named in Codex"))
        try await until { store.sessions[0].title == "Named in Codex" }
        #expect(store.sessions[0].renamed)
        made[0].feed.yield(.named("Named in Codex"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(made[0].names == ["Timeout for paused hooks"], "taking Codex's name sends nothing back")
        store.close(id)
    }

    private func until(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        if !condition() { Issue.record("the condition was still false after about 2 s", sourceLocation: sourceLocation) }
    }

    /// Named before its first turn, a Codex session's name reaches the thread once Codex starts it.
    @Test func aCodexSessionNamedBeforeItsThreadIsNamedWhenItStarts() async throws {
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f })
        let id = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/w/luna-notch"))
        store.rename(id, to: "Early name")
        try await Task.sleep(for: .milliseconds(50))
        #expect(made[0].names.isEmpty, "no thread yet")
        made[0].feed.yield(.started(sessionId: "t1"))
        try await until { !made[0].names.isEmpty }
        #expect(made[0].names == ["Early name"])
        store.close(id)
    }
}
