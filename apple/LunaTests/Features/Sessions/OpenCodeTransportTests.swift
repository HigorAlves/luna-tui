import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// OpenCode 2 through its own server (Labs: Session tools): the stream's
/// events, the requests, a permission into HookServer's queue and the click
/// back, on a fake server: OpenCode is not started here (nor installed on
/// the Mac this was built on; the shapes are OpenCode 2.0's as Ghostex drives it).
struct OpenCodeStreamTests {
    @Test func itsListenLineSaysWhereItAnswersLocalOnly() {
        #expect(OpenCodeStream.listenURL("opencode server listening on http://127.0.0.1:4096")?.absoluteString == "http://127.0.0.1:4096")
        #expect(OpenCodeStream.listenURL("listening on http://example.com:80") == nil, "never a server that isn't this Mac's")
        #expect(OpenCodeStream.listenURL("starting…") == nil)
    }

    @Test func anSSELineIsAnEvent() {
        let e = OpenCodeStream.event(#"data: {"type":"session.text.delta","data":{"sessionID":"s","delta":"Hi"}}"#)
        #expect(e?.kind == "session.text.delta")
        #expect(e?.data["delta"] as? String == "Hi")
        #expect(OpenCodeStream.event(": keep-alive") == nil)
        #expect(OpenCodeStream.event("data: not json") == nil)
    }

    @Test func textToolsAndTheTurnsEnd() {
        var s = OpenCodeStream(sessionId: "s")
        #expect(s.receive(kind: "session.text.delta", data: ["sessionID": "other", "delta": "x"]).isEmpty, "another session's")
        let first = s.receive(kind: "session.text.delta", data: ["sessionID": "s", "assistantMessageID": "m1", "ordinal": 0, "delta": "Look"])
        #expect(first == [.messageStarted(id: "m1:0"), .textDelta("Look")])
        #expect(s.receive(kind: "session.text.delta", data: ["sessionID": "s", "assistantMessageID": "m1", "ordinal": 0, "delta": "ing"]) == [.textDelta("ing")])
        let tool = s.receive(kind: "session.tool.called", data: ["sessionID": "s", "callID": "c1", "name": "bash", "input": ["command": "pnpm test"]])
        guard case .toolStarted(let t) = tool.first else { Issue.record("no tool"); return }
        #expect(t.id == "c1" && t.kind == .command && t.label == "Run · pnpm test" && t.detail == "pnpm test")
        let read = s.receive(kind: "session.tool.called", data: ["sessionID": "s", "callID": "c2", "name": "read", "input": ["filePath": "/w/a/App.swift"]])
        guard case .toolStarted(let r) = read.first else { Issue.record("no read"); return }
        #expect(r.label == "Read · App.swift" && r.kind == .read)
        #expect(s.receive(kind: "session.tool.success", data: ["sessionID": "s", "callID": "c1", "output": "ok"])
                == [.toolFinished(id: "c1", output: "ok", isError: false)])
        #expect(s.receive(kind: "session.tool.failed", data: ["sessionID": "s", "callID": "c2", "error": ["message": "no file"]])
                == [.toolFinished(id: "c2", output: "no file", isError: true)])
        #expect(s.receive(kind: "session.reasoning.delta", data: ["sessionID": "s", "delta": "hmm"]) == [.thinking("hmm")])
        #expect(s.receive(kind: "session.execution.succeeded", data: ["sessionID": "s"]) == [.turnEnded(TurnSummary())])
        #expect(s.receive(kind: "session.execution.failed", data: ["sessionID": "s", "error": ["message": "Provider refused"]]) == [.failed("Provider refused")])
        #expect(s.receive(kind: "session.execution.interrupted", data: ["sessionID": "s"]) == [.turnEnded(TurnSummary())])
    }

    @Test func aPermissionReadsAsTheQueueReadsItAndTheClickIsOnceOrReject() throws {
        let asked = try #require(OpenCodeStream.permission(["id": "per_1", "sessionID": "s", "action": "bash", "resources": ["pnpm test:release"]], cwd: "/w"))
        #expect(asked.id == "per_1")
        #expect(asked.payload["agent"] as? String == "opencode", "no notch pill: the notch's sessions are Claude Code's")
        #expect(asked.payload["tool_name"] as? String == "Bash")
        #expect((asked.payload["tool_input"] as? [String: Any])?["command"] as? String == "pnpm test:release")
        #expect(OpenCodeStream.reply(#"{"behavior":"allow"}"#)["decision"] as? String == "once")
        #expect(OpenCodeStream.reply(#"{"behavior":"allow","updatedPermissions":[1]}"#)["decision"] as? String == "once", "never OpenCode's always")
        #expect(OpenCodeStream.reply(#"{"behavior":"deny","message":"no"}"#)["decision"] as? String == "reject")
        #expect(OpenCodeStream.reply("")["decision"] as? String == "reject", "no decision is a denial")
    }

    @Test func otherCLIsAreListedNotOffered() {
        #expect(AgentKind.offered(opencode: false) == [.claudeCode, .codex])
        #expect(AgentKind.offered(opencode: true) == [.claudeCode, .codex, .opencode])
        #expect(MoreAgents.line(installed: []) == "Also: OpenCode (not installed), Cursor CLI (not in Luna yet), Gemini CLI (not in Luna yet), GitHub Copilot CLI (not in Luna yet).")
        #expect(MoreAgents.line(installed: ["opencode"]).hasPrefix("Also: Cursor CLI"))
        #expect(HarnessChoice.allCases.count == 5, "OpenCode is a session's engine, not a board choice")
    }
}

/// The transport on a fake server.
@MainActor
struct OpenCodeTransportTests {
    final class Server: @unchecked Sendable {
        let lock = NSLock()
        var requests: [(method: String, path: String, body: [String: Any], auth: String?)] = []
        func send(_ r: URLRequest) async throws -> (Data, Int) {
            let body = r.httpBody.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            let path = r.url?.path ?? ""
            lock.withLock { requests.append((r.httpMethod ?? "", path, body, r.value(forHTTPHeaderField: "Authorization"))) }
            if r.httpMethod == "POST", path == "/api/session" { return (Data(#"{"data":{"id":"ses_1"}}"#.utf8), 200) }
            if r.httpMethod == "GET", path == "/api/session/ses_9" { return (Data(#"{"error":{"message":"not found"}}"#.utf8), 404) }
            return (Data("{}".utf8), 200)
        }
        var paths: [String] { lock.withLock { requests.map { "\($0.method) \($0.path)" } } }
    }

    final class Held: @unchecked Sendable {
        let lock = NSLock()
        var asks: [(OpenCodeAsk, HookServer.StreamReply)] = []
        var released: [UUID] = []
        let token = UUID()
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(80)) }

    @Test func itMakesASessionSendsPromptsAndInterrupts() async throws {
        let server = Server()
        let t = OpenCodeTransport(cwd: URL(fileURLWithPath: "/w/luna"), send: { try await server.send($0) }, hold: { _, _ in nil }, release: { _ in })
        t.attach(base: URL(string: "http://127.0.0.1:4096")!, password: "pw")
        var events = t.events.makeAsyncIterator()
        try await t.start()
        #expect(await events.next() == .started(sessionId: "ses_1"))
        try await t.send("tighten the hook state")
        await t.interrupt()
        #expect(server.paths.prefix(3) == ["POST /api/session", "POST /api/session/ses_1/prompt", "POST /api/session/ses_1/interrupt"])
        let made = server.requests[0]
        #expect((made.body["location"] as? [String: Any])?["directory"] as? String == "/w/luna")
        #expect(server.requests[1].body["text"] as? String == "tighten the hook state")
        #expect(made.auth == "Basic " + Data("opencode:pw".utf8).base64EncodedString())
        t.stop()
    }

    @Test func aResumedSessionGoneIsMadeAgain() async throws {
        let server = Server()
        let t = OpenCodeTransport(cwd: URL(fileURLWithPath: "/w"), resume: "ses_9", send: { try await server.send($0) }, hold: { _, _ in nil }, release: { _ in })
        t.attach(base: URL(string: "http://127.0.0.1:1")!, password: "pw")
        await #expect(throws: OpenCodeTransport.Failure.self) { try await t.start() }
        #expect(server.paths == ["GET /api/session/ses_9"], "OpenCode's refusal is said, never hidden")
    }

    @Test func aPermissionJoinsTheQueueAndTheClickGoesBack() async throws {
        let server = Server(), held = Held()
        let t = OpenCodeTransport(cwd: URL(fileURLWithPath: "/w"), send: { try await server.send($0) },
                                  hold: { ask, reply in held.lock.withLock { held.asks.append((ask, reply)) }; return held.token },
                                  release: { token in held.lock.withLock { held.released.append(token) } })
        t.attach(base: URL(string: "http://127.0.0.1:4096")!, password: "pw")
        try await t.start()
        t.take(#"data: {"type":"permission.asked","data":{"id":"per_1","sessionID":"ses_1","action":"bash","resources":["rm -rf build"]}}"#)
        t.take(#"data: {"type":"permission.asked","data":{"id":"per_x","sessionID":"other","action":"bash","resources":["ls"]}}"#)
        await settle()
        #expect(held.asks.count == 1)
        #expect(held.asks.first?.0.id == "per_1")
        held.asks.first?.1.send(#"{"behavior":"allow"}"#)
        await settle()
        let reply = server.requests.last
        #expect(reply?.path == "/api/session/ses_1/permission/per_1/reply")
        #expect(reply?.body["decision"] as? String == "once")
        // Answered in OpenCode's own TUI: the card comes off.
        t.take(#"data: {"type":"permission.asked","data":{"id":"per_2","sessionID":"ses_1","action":"edit","resources":["a.swift"]}}"#)
        await settle()
        t.take(#"data: {"type":"permission.replied","data":{"requestID":"per_2","sessionID":"ses_1"}}"#)
        #expect(held.released == [held.token])
        t.stop()
    }

    @Test func notInTheTestHost() async {
        let t = OpenCodeTransport(cwd: URL(fileURLWithPath: "/w"))
        await #expect(throws: OpenCodeTransport.Failure.self) { try await t.start() }
    }
}
