import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A coordinator and its threads (Labs: Session tools, GxCoordinator pin 39):
/// a thread's final reply at each turn end is a report in its coordinator's
/// chat, queued while the coordinator works; a thread's held approval or
/// question is relayed there, answered through the same `HookServer.decide`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ThreadReportsTests {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aThreadsFinalReplyIsItsReport() throws {
        let messages = [AgentMessage(role: .user, text: "Release on PostToolUse"),
                        AgentMessage(role: .assistant, text: "Looking at register.js."),
                        AgentMessage(role: .tool, text: "Edit · register.js"),
                        AgentMessage(role: .assistant, text: "Done. register.js forwards tool_use_id on PostToolUse.")]
        #expect(ThreadReports.finalReply(messages) == "Done. register.js forwards tool_use_id on PostToolUse.")
        let thread = UUID()
        let report = try #require(ThreadReports.atTurnEnd(thread: thread, name: "Mod side", messages: messages, reportedThisTurn: false, at: at))
        #expect(report.thread == thread && report.name == "Mod side")
        let message = ThreadReports.message([report])
        #expect(message.hasPrefix("Thread report · Mod side · "))
        #expect(ThreadReports.parse(message) == [ThreadReports.Parsed(name: "Mod side", time: ThreadReports.time(at), text: report.text)])
    }

    @Test func noReportWhenItSaidNothingOrAlreadyReported() {
        let silent = [AgentMessage(role: .user, text: "go"), AgentMessage(role: .tool, text: "Read · a.swift")]
        #expect(ThreadReports.atTurnEnd(thread: UUID(), name: "A", messages: silent, reportedThisTurn: false, at: at) == nil)
        let said = silent + [AgentMessage(role: .assistant, text: "Done.")]
        #expect(ThreadReports.atTurnEnd(thread: UUID(), name: "A", messages: said, reportedThisTurn: true, at: at) == nil,
                "thread_report already said it this turn")
        // A reply from an earlier turn is not this turn's.
        let earlier = [AgentMessage(role: .assistant, text: "Old."), AgentMessage(role: .user, text: "again")]
        #expect(ThreadReports.finalReply(earlier) == nil)
    }

    @Test func severalReportsAreOneMessageAndParseBack() {
        let a = ThreadReports.Report(thread: UUID(), name: "Mod side", text: "Done.\nTests pass.", at: at)
        let b = ThreadReports.Report(thread: UUID(), name: "HookServer release", text: "Blocked on the routing tests.", at: at)
        let parsed = ThreadReports.parse(ThreadReports.message([a, b]))
        #expect(parsed.map(\.name) == ["Mod side", "HookServer release"])
        #expect(parsed.first?.text == "Done.\nTests pass.")
        #expect(ThreadReports.parse("Just a message of mine").isEmpty)
        let long = ThreadReports.Report(thread: UUID(), name: "X", text: String(repeating: "a", count: 20_000), at: at)
        #expect(ThreadReports.message([long]).count < ThreadReports.limit + 200, "a report is cut to its limit")
    }

    @Test func reportsWaitWhileTheCoordinatorWorks() {
        let r = ThreadReports.Report(thread: UUID(), name: "A", text: "Done.", at: at)
        #expect(ThreadReports.deliver([r], coordinatorBusy: true) == nil)
        #expect(ThreadReports.deliver([], coordinatorBusy: false) == nil)
        #expect(ThreadReports.deliver([r], coordinatorBusy: false) == ThreadReports.message([r]))
    }

    @Test func aThreadsHeldRequestIsRelayedToItsCoordinator() {
        let lead = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"))
        var waiting = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/a"), title: "HookServer release")
        waiting.coordinator = lead.id
        waiting.status = .approval
        waiting.pendingApproval = AgentApproval(id: "held-1", kind: .command, detail: "xcodebuild test", reason: nil)
        var working = AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/b"))
        working.coordinator = lead.id
        working.status = .working
        var stranger = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/q"))
        stranger.status = .approval
        let all = [lead, waiting, working, stranger]
        #expect(ThreadReports.relays(for: lead.id, in: all).map(\.id) == [waiting.id])
        #expect(ThreadReports.relays(for: stranger.id, in: all).isEmpty)
        #expect(ThreadReports.threads(of: lead.id, in: all).map(\.id) == [waiting.id, working.id])
    }
}

/// The same threads at work in `AgentSessionStore`, which builds its default
/// singletons and is waited on in real time: its own suite, so the pure rules above run in CI.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.serial))
struct ThreadReportsStoreTests {
    final class Fakes {
        var made: [FakeTransport] = []
    }

    private func store() -> (AgentSessionStore, Fakes) {
        let fakes = Fakes()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in
            let f = FakeTransport()
            fakes.made.append(f)
            return f
        })
        return (store, fakes)
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aCoordinatorAndItsThreadsCarryTheirRole() async throws {
        let (store, fakes) = store()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"), leads: true)
        let thread = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/a"), coordinator: lead)
        #expect(fakes.made[0].environment["LUNA_ROLE"] == "coordinator")
        #expect(fakes.made[1].environment["LUNA_ROLE"] == "thread")
        let threadSession = try #require(store.sessions.first { $0.id == thread })
        let saved = SavedSession(threadSession)
        #expect(saved.coordinator == lead)
        let back = try #require(saved.session)
        #expect(back.coordinator == lead)
        let leadSession = try #require(store.sessions.first { $0.id == lead })
        let leadBack = try #require(SavedSession(leadSession).session)
        #expect(leadBack.leads)
    }

    @Test func aThreadsTurnEndReachesItsCoordinatorAsItsNextMessage() async throws {
        let (store, fakes) = store()
        let lead = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p"), leads: true)
        let thread = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/p-worktrees/a"), coordinator: lead)
        let leadFake = fakes.made[0], threadFake = fakes.made[1]
        leadFake.feed.yield(.started(sessionId: "lead"))
        threadFake.feed.yield(.started(sessionId: "thread"))
        try await store.send("Split it up", to: lead)
        try await store.send("Release on PostToolUse", to: thread)
        threadFake.feed.yield(.message("Done. Mod tests pass."))
        threadFake.feed.yield(.turnEnded(TurnSummary()))
        await eventually { store.sessions.first { $0.id == thread }?.status == .idle }
        #expect(leadFake.sent == ["Split it up"], "the coordinator works: the report waits")
        leadFake.feed.yield(.turnEnded(TurnSummary()))
        await eventually { leadFake.sent.count == 2 }
        let report = try #require(leadFake.sent.last)
        #expect(report.hasPrefix("Thread report · "))
        #expect(report.contains("Done. Mod tests pass."))
        #expect(store.sessions.first { $0.id == lead }?.messages.last?.role == .user)
    }
}
