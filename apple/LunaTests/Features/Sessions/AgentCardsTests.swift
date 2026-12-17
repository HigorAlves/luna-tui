import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The cards at the end of a thread and the status line under it.
@MainActor
@Suite(.serialized)
struct AgentCardsTests {
    private var session: AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"), title: "t")
        s.agentSessionId = "abc"
        return s
    }

    @Test func theNotchesPendingItemsBelongToTheirSession() {
        let approval = ApprovalInfo(sessionId: "abc", tool: "Bash", command: "rm -rf build")
        #expect(AgentCards.pending(for: session, approval: approval, question: nil) == .claudeApproval(approval))
        let other = ApprovalInfo(sessionId: "zzz", tool: "Bash", command: "ls")
        #expect(AgentCards.pending(for: session, approval: other, question: nil) == .none)
        let q = PendingQuestion(sessionId: "abc", header: "CRM", question: "Which?", options: ["HubSpot", "Salesforce"])
        #expect(AgentCards.pending(for: session, approval: nil, question: q) == .claudeQuestion(q))
        var codex = AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/w"), title: "t")
        codex.agentSessionId = "thread-1"
        #expect(AgentCards.pending(for: codex, approval: approval, question: nil) == .none, "a Codex session never shows another's items")
        let codexAsk = ApprovalInfo(sessionId: "thread-1", tool: "Bash", command: "ls")
        #expect(AgentCards.pending(for: codex, approval: codexAsk, question: nil) == .claudeApproval(codexAsk),
                "Codex's approvals are held on the same queue and answered through the same card")
    }

    /// Each session shows its own waiting card, wherever it stands in the
    /// queue, not only the one at the head on the notch.
    @Test func eachSessionShowsItsOwnRequestFromTheWholeQueue() {
        let first = ApprovalInfo(sessionId: "zzz", tool: "Bash", command: "ls")
        let mine = ApprovalInfo(sessionId: "abc", tool: "Write", command: "a.txt")
        #expect(AgentCards.pending(for: session, approvals: [first, mine], questions: []) == .claudeApproval(mine))
        let q = PendingQuestion(sessionId: "abc", header: "h", question: "Which?", options: ["a"])
        let other = PendingQuestion(sessionId: "zzz", header: "h", question: "Other?", options: ["a"])
        #expect(AgentCards.pending(for: session, approvals: [first], questions: [other, q]) == .claudeQuestion(q))
        #expect(AgentCards.pending(for: session, approvals: [first], questions: [other]) == .none)
    }

    @Test func theStatusLineNamesTheWait() {
        let now = Date(timeIntervalSince1970: 1000)
        var s = session
        s.messages = [AgentMessage(role: .user, text: "do")]
        s.status = .approval
        #expect(StatusLine.text(for: s, now: now) == "Waiting for your approval")
        s.status = .question
        #expect(StatusLine.text(for: s, now: now) == "Waiting for your answer")
        s.status = .idle; s.lastActivity = now - 240
        #expect(StatusLine.text(for: s, now: now) == "Claude Code went idle · 4 m ago")
        s.lastActivity = now - 10
        #expect(StatusLine.text(for: s, now: now) == "Claude Code went idle")
        // The wait for the first token is named, with how long it has been; streaming text speaks for itself.
        s.status = .working; s.lastActivity = now - 12
        #expect(StatusLine.text(for: s, now: now) == "Claude Code is thinking · 12 s")
        s.lastActivity = now
        #expect(StatusLine.text(for: s, now: now) == "Claude Code is thinking")
        s.streaming = true
        #expect(StatusLine.text(for: s, now: now) == nil)
        s.streaming = false
        s.status = .failed("Codex is not signed in.")
        #expect(StatusLine.text(for: s, now: now) == "Codex is not signed in.")
        var empty = session; empty.status = .idle
        #expect(StatusLine.text(for: empty, now: now) == nil, "nothing to say before the first prompt")
    }

    /// A request held for a session Luna runs is the session's state too,
    /// wherever it waits in the queue: each session reads its own.
    @Test func aHeldRequestBecomesItsSessionsStatusWhereverItWaits() async throws {
        let held = HookServer.HeldRequests()
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, held: held)
        let a = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"))
        let b = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/w"))
        made[0].feed.yield(.started(sessionId: "held-1"))
        made[1].feed.yield(.started(sessionId: "thread-2"))
        try await store.send("do", to: a)
        try await store.send("do", to: b)
        await Task.yield(); try? await Task.sleep(for: .milliseconds(20))
        held.approvals = [ApprovalInfo(sessionId: "held-1", tool: "Write", command: "a.txt"),
                          ApprovalInfo(sessionId: "thread-2", tool: "Bash", command: "rm b")]
        await Task.yield(); try? await Task.sleep(for: .milliseconds(20))
        #expect(store.sessions.map(\.status) == [.approval, .approval], "the second in line is waiting too")
        #expect(store.sessions[1].pendingApproval?.detail == "rm b")
        held.approvals = [held.approvals[1]]
        await Task.yield(); try? await Task.sleep(for: .milliseconds(20))
        #expect(store.sessions[0].status == .working, "answered: the turn goes on")
        #expect(store.sessions[1].status == .approval && store.sessions[0].pendingApproval == nil)
        held.approvals = []
        held.questions = [PendingQuestion(sessionId: "held-1", header: "h", question: "q", options: ["a"])]
        await Task.yield(); try? await Task.sleep(for: .milliseconds(20))
        #expect(store.sessions[0].status == .question && store.sessions[1].status == .working)
        held.questions = []
        await Task.yield(); try? await Task.sleep(for: .milliseconds(20))
        #expect(store.sessions[0].status == .working)
        store.close(a); store.close(b)
    }
}
