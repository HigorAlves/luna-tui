import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A step only you can do (Labs: Session tools, GxAutomation pin 45): an
/// agent's `needs_you` on Luna's MCP puts a step in Needs you and the
/// notch's Inbox; Done or Not now goes back as the tool's reply; three open
/// a session at most. It never approves, answers or starts anything.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct NeedsYouToolTests {
    final class Told: @unchecked Sendable {
        var lines: [(UUID, String)] = []
    }

    private func desk(hold: Duration = .seconds(30), told: Told = Told(), sleeper: ManualSleeper? = nil) -> SessionAskDesk {
        guard let sleeper else { return SessionAskDesk(holdFor: hold, tell: { told.lines.append(($0, $1)) }) }
        return SessionAskDesk(holdFor: hold, tell: { told.lines.append(($0, $1)) }, sleep: { await sleeper.sleep($0) })
    }

    @Test func theHostListsNeedsYouOnlyWithSessionTools() async throws {
        let on = LunaMCPHost.tools(ticket: false, sessionTools: true).compactMap { $0["name"] as? String }
        #expect(on.contains("needs_you"))
        let off = LunaMCPHost.tools(ticket: false, sessionTools: false).compactMap { $0["name"] as? String }
        #expect(!off.contains("needs_you"), "off means as if never built")
        let schema = LunaMCPHost.tools(ticket: false, sessionTools: true).first { $0["name"] as? String == "needs_you" }?["inputSchema"] as? [String: Any]
        #expect(schema?["required"] as? [String] == ["title", "why"])
        #expect(ClaudeProtocol.lunaTools.contains("mcp__luna__needs_you"), "Luna's own tool: no permission card for it")
    }

    @Test func aStepParsesFromTheCall() {
        let s = SessionAsks.step(from: #"{"title":"  Sign in to Sentry in your browser ","why":"The sentry MCP server needs a fresh sign-in."}"#)
        #expect(s?.title == "Sign in to Sentry in your browser")
        #expect(s?.why == "The sentry MCP server needs a fresh sign-in.")
        #expect(SessionAsks.step(from: #"{"title":"","why":"x"}"#) == nil, "a step needs a title")
        #expect(SessionAsks.step(from: "nope") == nil)
        let long = SessionAsks.step(from: ModBridge.json(["title": String(repeating: "a", count: 500), "why": "x"]))
        #expect((long?.title.count ?? 0) <= SessionAsks.titleLimit)
    }

    @Test func aStepJoinsTheInboxAndDoneIsTheReply() async throws {
        let d = desk()
        let session = UUID()
        let call = Task { await d.needsYou(session: session, agentSessionId: "c1", who: "Claude Code in Tighten the hook state",
                                           project: "luna-notch", title: "Sign in to Sentry", why: "To read the crash.") }
        await soon { !d.steps.isEmpty }
        let step = try #require(d.steps.first)
        var sources = InboxQueue.Sources()
        sources.steps = d.steps
        let entries = InboxQueue.entries(sources)
        let entry = try #require(entries.first)
        #expect(entry.kind == .step)
        #expect(NeedsYou(entries: entries).count == 1, "counted by NeedsYou")
        #expect(NeedsYou(entries: entries).steps == 1)
        #expect(InboxQueue.title(entry) == "Sign in to Sentry")
        #expect(InboxQueue.buttons(entry).map(\.action) == [.stepDone, .notNow, .openSession])
        #expect(InboxQueue.primary(entry) == .stepDone)
        #expect(!entry.kind.blocksAnAgent, "the notch never opens unasked for it")
        d.resolve(step.id, .done)
        let reply = await call.value
        #expect(!reply.isError)
        #expect(reply.text.contains("done"))
        #expect(d.steps.isEmpty)
    }

    @Test func notNowIsTheReplyToo() async throws {
        let d = desk()
        let call = Task { await d.needsYou(session: UUID(), agentSessionId: nil, who: "Codex", project: nil, title: "Plug in the phone", why: "To run on it.") }
        await soon { !d.steps.isEmpty }
        d.resolve(try #require(d.steps.first).id, .notNow)
        let reply = await call.value
        #expect(reply.text == SessionAsks.reply(.notNow, title: "Plug in the phone"))
    }

    @Test func aSessionHoldsThreeAtMost() async throws {
        let d = desk()
        let session = UUID()
        var calls: [Task<LunaMCPHost.ToolResult, Never>] = []
        for i in 0..<3 {
            calls.append(Task { await d.needsYou(session: session, agentSessionId: nil, who: "Claude Code", project: nil, title: "Step \(i)", why: "w") })
        }
        await soon { d.steps.count == 3 }
        let fourth = await d.needsYou(session: session, agentSessionId: nil, who: "Claude Code", project: nil, title: "Step 4", why: "w")
        #expect(fourth.isError)
        #expect(d.steps.count == 3)
        // Another session has its own three.
        let other = Task { await d.needsYou(session: UUID(), agentSessionId: nil, who: "Codex", project: nil, title: "Other", why: "w") }
        await soon { d.steps.count == 4 }
        d.closed(session: session)
        for c in calls { #expect(await c.value.text == SessionAsks.reply(.closed, title: "")) }
        #expect(d.steps.count == 1, "a closed session's steps go with it")
        d.resolve(try #require(d.steps.first).id, .done)
        _ = await other.value
    }

    @Test func aHoldThatRunsOutLeavesTheStepAndDoneLaterIsYourClick() async throws {
        let told = Told()
        let sleeper = ManualSleeper()
        let d = desk(hold: .milliseconds(50), told: told, sleeper: sleeper)
        let session = UUID()
        let call = Task { await d.needsYou(session: session, agentSessionId: nil, who: "Claude Code", project: nil, title: "Sign in", why: "w") }
        await sleeper.untilWaiting(1)
        sleeper.fire()
        let reply = await call.value
        #expect(reply.text == SessionAsks.reply(.stillOpen, title: "Sign in"))
        let step = try #require(d.steps.first, "still in Needs you")
        d.resolve(step.id, .done)
        #expect(told.lines.count == 1)
        #expect(told.lines.first?.0 == session)
        #expect(told.lines.first?.1 == SessionAsks.later(.done, title: "Sign in"))
        #expect(d.steps.isEmpty)
    }
}
