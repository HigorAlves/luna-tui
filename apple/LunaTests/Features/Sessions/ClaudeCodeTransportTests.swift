import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Stand-in `claude -p` processes: shell scripts that answer `initialize`,
/// then play a recorded turn (`ClaudeFixture`) or wait to be interrupted.
/// Each writes its pid, arguments and stdin beside itself.
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct ClaudeCodeTransportTests {
    private struct Fake {
        let dir: URL
        var executable: URL { dir.appendingPathComponent("claude") }
        func read(_ name: String) -> String {
            (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        var launches: [String] { read("args").split(separator: "\n").map(String.init) }
        var stdin: String { read("stdin") }
        var pids: [pid_t] { read("pid").split(separator: "\n").compactMap { pid_t($0) } }
    }

    private static let header = """
        #!/bin/sh
        dir="$(dirname "$0")"
        echo "$@" >> "$dir/args"
        echo $$ >> "$dir/pid"
        IFS= read -r line; echo "$line" >> "$dir/stdin"

        """

    private func fake(_ body: String) throws -> Fake {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("luna-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try ClaudeFixture.readTurn.write(to: dir.appendingPathComponent("turn.jsonl"), atomically: true, encoding: .utf8)
        let script = dir.appendingPathComponent("claude")
        try (Self.header + body).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return Fake(dir: dir)
    }

    /// Plays the recorded turn after the prompt, then waits for stdin to close.
    private func replaying() throws -> Fake {
        try fake("""
            head -n 1 "$dir/turn.jsonl"
            IFS= read -r line; echo "$line" >> "$dir/stdin"
            tail -n +2 "$dir/turn.jsonl"; echo
            while IFS= read -r line; do echo "$line" >> "$dir/stdin"; done
            """)
    }

    /// Starts a reply and keeps it open until it is interrupted.
    private func working() throws -> Fake {
        try fake("""
            echo '{"type":"control_response","response":{"subtype":"success","request_id":"luna-init","response":{}}}'
            IFS= read -r line; echo "$line" >> "$dir/stdin"
            echo '{"type":"system","subtype":"init","session_id":"s-work"}'
            echo '{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1","model":"fake"}}}'
            while IFS= read -r line; do
              echo "$line" >> "$dir/stdin"
              case "$line" in *'"interrupt"'*) exit 0;; esac
            done
            """)
    }

    /// What the transport put in front of the user, and took back.
    final class Desk: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [ClaudePermission] = []
        private var released: [UUID] = []
        /// How the user answers each request, at once; nil leaves it waiting.
        var answer: [String: Any]? = ["behavior": "allow", "updatedInput": [:]]
        var asks: [ClaudePermission] { lock.withLock { asked } }
        var releases: [UUID] { lock.withLock { released } }
        let token = UUID()

        var hold: ClaudeCodeTransport.Hold {
            { [self] ask, _, reply in
                lock.withLock { asked.append(ask) }
                if let answer { reply.send(ModBridge.json(answer)) }
                return token
            }
        }
        var release: ClaudeCodeTransport.Release { { [self] token in lock.withLock { released.append(token) } } }
    }

    private func transport(_ fake: Fake, deadline: Duration = .seconds(90), desk: Desk = Desk(),
                           warm: ClaudeWarmPool? = nil) -> ClaudeCodeTransport {
        let url = fake.executable
        return ClaudeCodeTransport(cwd: fake.dir, permissionMode: "default", locate: { url }, startupDeadline: deadline,
                                   hold: desk.hold, release: desk.release, warm: warm)
    }

    /// Asks to run a command, waits for the answer on stdin, then finishes.
    private func asking() throws -> Fake {
        try fake("""
            echo '{"type":"control_response","response":{"subtype":"success","request_id":"luna-init","response":{}}}'
            IFS= read -r line; echo "$line" >> "$dir/stdin"
            echo '{"type":"system","subtype":"init","session_id":"s-ask"}'
            echo '{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"mkdir out"}}}'
            while IFS= read -r line; do
              echo "$line" >> "$dir/stdin"
              case "$line" in *control_response*req-1*|*req-1*control_response*)
                echo '{"type":"result","subtype":"success","is_error":false,"session_id":"s-ask","total_cost_usd":0.01,"duration_ms":5}';;
              esac
            done
            """)
    }

    /// Events until `until` matches (that one included).
    private func collect(_ t: ClaudeCodeTransport, until: @escaping @Sendable (AgentEvent) -> Bool) -> Task<[AgentEvent], Never> {
        Task {
            var seen: [AgentEvent] = []
            for await e in t.events {
                seen.append(e)
                if until(e) { break }
            }
            return seen
        }
    }

    private static func ended(_ e: AgentEvent) -> Bool {
        switch e { case .turnEnded, .failed, .exited: true; default: false }
    }

    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(30)) }
        if !condition() { Issue.record("the condition was still false after about 3 s", sourceLocation: sourceLocation) }
    }

    @Test func aTurnIsOneProcessFromInitializeToResult() async throws {
        let fake = try replaying()
        let t = transport(fake)
        try await t.start()
        #expect(fake.launches.isEmpty, "no process until there is something to say")
        let reader = collect(t, until: Self.ended)
        try await t.send("Read README.md")
        let seen = await reader.value
        #expect(seen.contains(.started(sessionId: "77f58c2f-7b51-4141-8298-9b3c7a7b267f")))
        #expect(seen.compactMap { if case .textDelta(let s) = $0 { s } else { nil } }.joined() == "Lantern")
        guard case .turnEnded(let summary) = try #require(seen.last) else { Issue.record("\(seen)"); return }
        #expect(summary.model == "claude-haiku-5-5")
        #expect(fake.stdin.contains(#""subtype":"initialize""#))
        let pid = try #require(fake.pids.first)
        try await eventually { kill(pid, 0) != 0 }
        #expect(kill(pid, 0) != 0, "the process ends with the turn")
        t.stop()
    }

    @Test func theNextTurnResumesTheSession() async throws {
        let fake = try replaying()
        let t = transport(fake)
        try await t.start()
        var reader = collect(t, until: Self.ended)
        try await t.send("one")
        _ = await reader.value
        reader = collect(t, until: Self.ended)
        try await t.send("two")
        _ = await reader.value
        #expect(fake.launches.count == 2)
        #expect(fake.launches.last?.contains("--resume 77f58c2f-7b51-4141-8298-9b3c7a7b267f") == true)
        t.stop()
    }

    @Test func choicesMadeBetweenTurnsAreTheNextRunsFlags() async throws {
        let fake = try replaying()
        let t = transport(fake)
        try await t.start()
        try await t.setModel("sonnet")
        try await t.setMode("plan")
        try await t.setEffort("low")
        #expect(fake.launches.isEmpty, "nothing restarts: there is nothing running")
        let reader = collect(t, until: Self.ended)
        try await t.send("hi")
        _ = await reader.value
        let args = try #require(fake.launches.first)
        #expect(args.contains("--model sonnet") && args.contains("--permission-mode plan") && args.contains("--effort low"))
        t.stop()
    }

    @Test func choicesMadeMidTurnAreControlRequests() async throws {
        let fake = try working()
        let t = transport(fake)
        try await t.start()
        let reader = collect(t, until: Self.ended)
        try await t.send("work")
        try await eventually { fake.stdin.contains(#""type":"user""#) }
        try await t.setModel("sonnet")
        try await t.setMode("acceptEdits")
        try await eventually { fake.stdin.contains("set_permission_mode") }
        #expect(fake.stdin.contains(#""subtype":"set_model""#) && fake.stdin.contains(#""model":"sonnet""#))
        #expect(fake.launches.count == 1, "no restart")
        await t.interrupt()
        let seen = await reader.value
        #expect(seen.last == .turnEnded(TurnSummary()), "a stopped turn ends, it does not fail: \(seen)")
        #expect(fake.stdin.contains(#""subtype":"interrupt""#))
        t.stop()
    }

    @Test func aRunThatNeverAnswersFails() async throws {
        let fake = try fake("cat > /dev/null")
        let t = transport(fake, deadline: .milliseconds(300))
        try await t.start()
        let reader = collect(t, until: Self.ended)
        try await t.send("hi")
        #expect(await reader.value.last == .failed("Claude Code did not start."))
        t.stop()
    }

    @Test func closingTheSessionEndsItsStream() async throws {
        let fake = try working()
        let t = transport(fake)
        try await t.start()
        let reader = collect(t, until: { if case .exited = $0 { true } else { false } })
        try await t.send("work")
        try await eventually { fake.stdin.contains(#""type":"user""#) }
        t.stop()
        let seen = await reader.value
        #expect(seen.last == .exited(0))
        #expect(!seen.contains { if case .failed = $0 { true } else { false } }, "closing is not a failure: \(seen)")
    }

    @Test func aPermissionCheckIsAnsweredByTheUsersClick() async throws {
        let fake = try asking()
        let desk = Desk()
        let t = transport(fake, desk: desk)
        try await t.start()
        let reader = collect(t, until: Self.ended)
        try await t.send("make the folder")
        let seen = await reader.value
        #expect(desk.asks.map(\.tool) == ["Bash"])
        #expect(desk.asks.first?.sessionId == "s-ask")
        #expect(fake.stdin.contains(#""request_id":"req-1""#) && fake.stdin.contains(#""behavior":"allow""#))
        guard case .turnEnded = try #require(seen.last) else { Issue.record("\(seen)"); return }
        try await eventually { desk.releases == [desk.token] }
        #expect(desk.releases == [desk.token], "the ended run leaves nothing held")
        t.stop()
    }

    @Test func stoppingATurnDeniesWhatItWaitsOn() async throws {
        let fake = try asking()
        let desk = Desk()
        desk.answer = nil
        let t = transport(fake, desk: desk)
        try await t.start()
        let reader = collect(t, until: Self.ended)
        try await t.send("make the folder")
        try await eventually { !desk.asks.isEmpty }
        await t.interrupt()
        _ = await reader.value
        #expect(fake.stdin.contains(#""behavior":"deny""#), "Claude is told no before it is stopped")
        #expect(fake.stdin.contains(#""subtype":"interrupt""#))
        t.stop()
    }

    /// Closing the session takes what its run holds off the queue as it stops,
    /// whether or not Claude's session id was ever heard.
    @Test func closingReleasesWhatTheRunHolds() async throws {
        let fake = try asking()
        let desk = Desk()
        desk.answer = nil
        let t = transport(fake, desk: desk)
        try await t.start()
        try await t.send("make the folder")
        try await eventually { !desk.asks.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        t.stop()
        #expect(desk.releases == [desk.token], "released before stop returned")
    }

    /// A queued message about to start the next turn: no spare is made, which
    /// would race it, never be adopted, and evict another session's.
    @Test func noSpareWhenTheNextTurnIsAlreadyComing() async throws {
        let fake = try replaying()
        let pool = ClaudeWarmPool()
        let t = transport(fake, warm: pool)
        try await t.start()
        let reader = collect(t, until: Self.ended)
        try await t.send("one")
        t.expectTurn()
        _ = await reader.value
        try await Task.sleep(for: .milliseconds(400))
        #expect(pool.count == 0 && fake.launches.count == 1)
        t.stop()
    }

    /// The session was open before the tools were turned on: its next turn has the rule, a spare made without it is
    /// no match, and a run launched without it has none of the tools.
    @Test func theRuleIsEachLaunchsOwn() async throws {
        final class Flag: @unchecked Sendable { private let lock = NSLock(); private var on = false; var value: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } } }
        let flag = Flag()
        let fake = try replaying()
        let cli = fake.executable
        let t = ClaudeCodeTransport(cwd: fake.dir, locate: { cli }, hold: Desk().hold, release: Desk().release, warm: nil, guards: { flag.value })
        _ = t.deny(["Bash(gh api *)"])
        try await t.start()
        for (on, turn) in [(false, "one"), (true, "two"), (false, "three")] {
            flag.value = on
            let reader = collect(t, until: Self.ended)
            try await t.send(turn)
            _ = await reader.value
            let args = try #require(fake.launches.last)
            #expect(args.contains("Bash(gh api *)") && args.contains("Read(~/.config/hardness/**)") == on, "\(turn)")
        }
        #expect(fake.launches.count == 3)
        t.stop()
        func names(_ guarded: Bool) async -> String {
            let host = t.toolsHost(guarded: guarded, machineTools: { true })
            let body = ModBridge.json(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
            return await host.answer(.init(method: "POST", path: "/mcp", headers: ["authorization": "Bearer \(host.token)"], body: Data(body.utf8))).1
        }
        #expect(await names(true).contains("ticket_propose"))
        #expect(await names(false).contains("ticket_propose") == false, "launched without the rule, it has none, whatever the flag says now")
    }

    @Test func eachRunHasLunasToolsForAsLongAsItLives() async throws {
        let fake = try replaying()
        let t = transport(fake)
        t.setEnvironment(["LUNA_TASK": "T-1", "LUNA_TASK_TOKEN": "tok"])
        try await t.start()
        let reader = collect(t, until: Self.ended)
        try await t.send("hi")
        _ = await reader.value
        let args = try #require(fake.launches.first)
        let match = try #require(args.firstMatch(of: /luna-mcp\/(\d+)-/))
        let port = match.output.1
        #expect(args.contains("--mcp-config") && !args.contains("Bearer ") && !args.contains("Authorization"), "its token is in no argv: ps shows those to anyone")
        // The run is over: so is its server.
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        var refused = false
        for _ in 0..<100 where !refused {
            do { _ = try await URLSession.shared.data(from: url); try await Task.sleep(for: .milliseconds(20)) } catch is CancellationError { throw CancellationError() } catch { refused = true }
        }
        #expect(refused, "its server stopped with the run")
        t.stop()
    }

    @Test func theNextTurnIsAlreadyStarted() async throws {
        let fake = try replaying()
        let pool = ClaudeWarmPool()
        let t = transport(fake, warm: pool)
        try await t.start()
        var reader = collect(t, until: Self.ended)
        try await t.send("one")
        _ = await reader.value
        try await eventually { fake.launches.count == 2 && pool.count == 1 }
        #expect(fake.launches.count == 2, "the spare starts once the turn ends")
        #expect(fake.launches.last?.contains("--resume 77f58c2f-7b51-4141-8298-9b3c7a7b267f") == true)
        let lines = fake.stdin.split(separator: "\n").count
        reader = collect(t, until: Self.ended)
        try await t.send("two")
        let seen = await reader.value
        guard case .turnEnded = try #require(seen.last) else { Issue.record("\(seen)"); return }
        #expect(fake.stdin.split(separator: "\n").count > lines, "the spare got initialize and the prompt only when adopted")
        #expect(fake.launches.count >= 2 && fake.launches.count <= 3, "turn two ran on the spare (and the next spare may be starting)")
        t.stop()
        #expect(pool.count == 0, "closing the session ends its spare")
    }

    @Test func aSpareWithOtherFlagsIsNotUsed() async throws {
        let fake = try replaying()
        let pool = ClaudeWarmPool()
        let t = transport(fake, warm: pool)
        try await t.start()
        var reader = collect(t, until: Self.ended)
        try await t.send("one")
        _ = await reader.value
        try await eventually { pool.count == 1 }
        try await t.setModel("sonnet")
        reader = collect(t, until: Self.ended)
        try await t.send("two")
        _ = await reader.value
        try #require(fake.launches.count >= 3)
        #expect(fake.launches[2].contains("--model sonnet"), "turn two started cold with the new model")
        t.stop()
    }
}
