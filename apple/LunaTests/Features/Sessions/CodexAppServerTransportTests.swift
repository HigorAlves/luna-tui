import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Stand-in `codex app-server` processes, one per turn: shell scripts that
/// answer each request by its id, like Codex, and log what they were sent.
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct CodexAppServerTransportTests {
    /// Takes the fakes' folders away when the test ends.
    private let temps = TestTemporaries()

    private struct Fake {
        let dir: URL
        var executable: URL { dir.appendingPathComponent("codex") }
        var requests: String { (try? String(contentsOf: dir.appendingPathComponent("requests"), encoding: .utf8)) ?? "" }
        var launches: Int { ((try? String(contentsOf: dir.appendingPathComponent("pid"), encoding: .utf8)) ?? "").split(separator: "\n").count }
    }

    /// `turn` is what the server says once the turn starts; `onReply` what it says to an answer.
    private func fake(turn: String, onReply: String = "", silent: Bool = false) throws -> Fake {
        let dir = try temps.folder()
        let script = dir.appendingPathComponent("codex")
        try (silent ? "#!/bin/sh\ncat > /dev/null\n" : """
        #!/bin/sh
        dir="$(dirname "$0")"
        echo $$ >> "$dir/pid"
        while IFS= read -r line; do
          echo "$line" >> "$dir/requests"
          id=$(echo "$line" | sed -n 's/^{"id":\\([0-9]*\\).*/\\1/p')
          case "$line" in
            *'"method":"initialize"'*) echo "{\\"id\\":$id,\\"result\\":{\\"userAgent\\":\\"fake\\"}}" ;;
            *'"method":"thread/start"'*|*'"method":"thread/resume"'*)
              echo '{"method":"thread/started","params":{"thread":{"id":"t1"}}}'
              echo "{\\"id\\":$id,\\"result\\":{\\"thread\\":{\\"id\\":\\"t1\\"}}}" ;;
            *'"method":"thread/name/set"'*)
              echo "{\\"id\\":$id,\\"result\\":{}}"
              echo '{"method":"thread/name/updated","params":{"threadId":"t1","threadName":"Timeout for paused hooks"}}' ;;
            *'"method":"model/list"'*) echo "{\\"id\\":$id,\\"result\\":{\\"data\\":[{\\"id\\":\\"gpt-6-luna\\",\\"displayName\\":\\"GPT 6 Luna\\",\\"hidden\\":false,\\"supportedReasoningEfforts\\":[{\\"reasoningEffort\\":\\"low\\"}]}]}}" ;;
            *'"method":"skills/list"'*) echo "{\\"id\\":$id,\\"result\\":{\\"data\\":[{\\"name\\":\\"review\\",\\"shortDescription\\":\\"Review a PR\\",\\"path\\":\\"/s/review\\",\\"enabled\\":true}]}}" ;;
            *'"method":"turn/start"'*)
              echo "{\\"id\\":$id,\\"result\\":{\\"turn\\":{\\"id\\":\\"u1\\"}}}"
              echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'
        \(turn)
              ;;
            *'"method":"turn/interrupt"'*)
              echo "{\\"id\\":$id,\\"result\\":{}}"
              echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"interrupted"}}}' ;;
            *'"decision"'*|*'"answers"'*)
        \(onReply)
              ;;
          esac
        done
        """).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return Fake(dir: dir)
    }

    private static let replyAndFinish = """
          echo '{"method":"item/started","params":{"threadId":"t1","turnId":"u1","item":{"type":"agentMessage","id":"m","text":""}}}'
          echo '{"method":"item/agentMessage/delta","params":{"threadId":"t1","turnId":"u1","itemId":"m","delta":"hi"}}'
          echo '{"method":"item/completed","params":{"threadId":"t1","turnId":"u1","item":{"type":"agentMessage","id":"m","text":"hi"}}}'
          echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed","durationMs":5}}}'
    """

    private func collect(_ t: CodexAppServerTransport) -> Task<[AgentEvent], Never> {
        Task {
            var seen: [AgentEvent] = []
            for await e in t.events {
                seen.append(e)
                switch e { case .turnEnded, .failed, .exited: return seen; default: continue }
            }
            return seen
        }
    }

    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(30)) }
        if !condition() { Issue.record("the condition was still false after about 3 s", sourceLocation: sourceLocation) }
    }

    @Test func aTurnIsOneProcessWithItsWholePolicy() async throws {
        let fake = try fake(turn: Self.replyAndFinish)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable)
        try await t.start()
        try await t.setMode("read-only")
        #expect(fake.launches == 0, "no process until there is something to say")
        let reader = collect(t)
        try await t.send("hello")
        let seen = await reader.value
        #expect(seen.contains(.started(sessionId: "t1")))
        #expect(seen.contains(.models([AgentModel(id: "gpt-6-luna", label: "GPT 6 Luna", efforts: ["low"])])))
        #expect(seen.compactMap { if case .textDelta(let s) = $0 { s } else { nil } }.joined() == "hi")
        #expect(seen.last == .turnEnded(TurnSummary(durationMs: 5)))
        let r = fake.requests
        #expect(r.contains(#""experimentalApi":true"#) && r.contains(#""method":"initialized""#))
        #expect(r.contains(#""approvalPolicy":"never""#) && r.contains(#""type":"readOnly""#), "the mode's policy rides on the turn")
        try await eventually { fake.launches == 1 }
        #expect(fake.launches == 1, "one process for the turn")
        t.stop()
    }

    @Test func theNextTurnResumesTheThread() async throws {
        let fake = try fake(turn: Self.replyAndFinish)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable)
        try await t.start()
        var reader = collect(t)
        try await t.send("one")
        _ = await reader.value
        reader = collect(t)
        try await t.send("/review two")
        _ = await reader.value
        let r = fake.requests
        #expect(fake.launches == 2)
        #expect(r.contains(#""method":"thread/resume""#) && r.contains(#""excludeTurns":true"#) && r.contains(#""threadId":"t1""#))
        #expect(r.components(separatedBy: #""method":"model/list""#).count == 2, "the catalog is asked once a session")
        #expect(r.contains(#""type":"skill""#) && r.contains(#""text":"two""#), "a leading /skill becomes a skill item")
        t.stop()
    }

    /// Holds what the transport puts in front of the user, answering at once.
    final class Desk: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [CodexAsk] = []
        var answer: [String: Any]? = ["behavior": "allow", "updatedPermissions": [[:]]]
        var asks: [CodexAsk] { lock.withLock { held } }
        var hold: CodexAppServerTransport.Hold {
            { [self] ask, _, _, reply in
                lock.withLock { held.append(ask) }
                if let answer { reply.send(ModBridge.json(answer)) }
                return UUID()
            }
        }
    }

    @Test func anApprovalGoesThroughTheSameCardsAndBackOnItsId() async throws {
        let fake = try fake(turn: """
              echo '{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"t1","turnId":"u1","itemId":"c","command":"ls"}}'
        """, onReply: Self.replyAndFinish)
        let desk = Desk()
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable, hold: desk.hold, release: { _ in })
        try await t.start()
        let reader = collect(t)
        try await t.send("list")
        _ = await reader.value
        #expect(desk.asks.map(\.kind) == [.command])
        #expect(fake.requests.contains(#""id":0"#) && fake.requests.contains(#""decision":"acceptForSession""#))
        t.stop()
    }

    /// Closing the session takes what it holds off HookServer's queue before
    /// `stop` returns: no card is left up, and the queue behind it moves.
    @Test func closingReleasesWhatItHolds() async throws {
        let fake = try fake(turn: """
              echo '{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"t1","turnId":"u1","itemId":"c","command":"ls"}}'
        """)
        let desk = Desk()
        desk.answer = nil
        let token = UUID()
        let released = Released()
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable,
                                        hold: { ask, s, c, r in _ = await desk.hold(ask, s, c, r); return token },
                                        release: { released.add($0) })
        try await t.start()
        try await t.send("list")
        try await eventually { !desk.asks.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        t.stop()
        #expect(released.tokens == [token], "released as it stopped")
    }

    final class Released: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [UUID] = []
        var tokens: [UUID] { lock.withLock { all } }
        func add(_ token: UUID) { lock.withLock { all.append(token) } }
    }

    @Test func stopInterruptsTheTurn() async throws {
        let fake = try fake(turn: "")
        let desk = Desk()
        desk.answer = nil
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable, hold: desk.hold, release: { _ in })
        try await t.start()
        let reader = collect(t)
        try await t.send("work")
        try await eventually { fake.requests.contains("turn/start") }
        try await Task.sleep(for: .milliseconds(200))
        await t.interrupt()
        let seen = await reader.value
        #expect(fake.requests.contains(#""method":"turn/interrupt""#) && fake.requests.contains(#""turnId":"u1""#))
        #expect(!seen.contains { if case .failed = $0 { true } else { false } }, "a stopped turn ends, it does not fail: \(seen)")
        t.stop()
    }

    @Test func aServerThatNeverAnswersFails() async throws {
        let fake = try fake(turn: "", silent: true)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable, startupDeadline: .milliseconds(300))
        try await t.start()
        let reader = collect(t)
        try await t.send("hi")
        #expect(await reader.value.last == .failed("Codex did not start."))
        t.stop()
    }

    @Test func aServerThatRefusesSaysWhyInTheUsersWords() {
        #expect(CodexAppServerTransport.Refused(message: "not logged in").errorDescription == "Codex is not signed in. Run codex login in a terminal.")
        #expect(CodexAppServerTransport.Refused(message: "auth required").errorDescription == "Codex is not signed in. Run codex login in a terminal.")
        #expect(CodexAppServerTransport.Refused(message: "quota").errorDescription == "quota")
    }

    @Test func aMessageMidTurnSteersIt() async throws {
        let fake = try fake(turn: """
              echo '{"method":"item/started","params":{"threadId":"t1","turnId":"u1","item":{"type":"userMessage","id":"p","content":[{"type":"text","text":"work"}]}}}'
        """)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable, hold: Desk().hold, release: { _ in })
        try await t.start()
        let reader = collect(t)
        try await t.send("work")
        try await eventually { fake.requests.contains("turn/start") }
        try await Task.sleep(for: .milliseconds(200))
        let id = UUID()
        #expect(await t.steer("and this", id: id))
        try await eventually { fake.requests.contains("turn/steer") }
        #expect(fake.requests.contains(#""expectedTurnId":"u1""#) && fake.requests.contains(#""text":"and this""#))
        await t.interrupt()
        let seen = await reader.value
        #expect(seen.contains(.steer(id: id, delivered: false)), "never echoed: it waits for the next turn")
        t.stop()
    }

    @Test func eachRunCarriesLunasToolsUnderItsOwnKey() async throws {
        let fake = try fake(turn: Self.replyAndFinish)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable, hold: Desk().hold, release: { _ in })
        t.setEnvironment(["LUNA_TASK": "T-1", "LUNA_TASK_TOKEN": "tok"])
        try await t.start()
        let reader = collect(t)
        try await t.send("hi")
        _ = await reader.value
        let r = fake.requests
        #expect(r.contains(#""mcp_servers.luna""#) && r.contains("http://127.0.0.1:") && r.contains(#""Authorization":"Bearer "#))
        let port = try #require(r.firstMatch(of: /127\.0\.0\.1:(\d+)\/mcp/)?.output.1)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        var refused = false
        for _ in 0..<100 where !refused {
            do { _ = try await URLSession.shared.data(from: url); try await Task.sleep(for: .milliseconds(20)) } catch is CancellationError { throw CancellationError() } catch { refused = true }
        }
        #expect(refused, "the run is over: so is its server")
        t.stop()
    }

    @Test func compactRunsCodexsOwnRequestWhenNoSkillIsNamedSo() async throws {
        let fake = try fake(turn: Self.replyAndFinish)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable, hold: Desk().hold, release: { _ in })
        try await t.start()
        var reader = collect(t)
        try await t.send("one")
        _ = await reader.value
        reader = collect(t)
        try await t.send("/compact")
        try await eventually { fake.requests.contains(#""method":"thread/compact/start""#) }
        t.stop()
        _ = await reader.value
        #expect(fake.requests.contains(#""method":"thread/compact/start""#))
        #expect(fake.requests.components(separatedBy: #""method":"turn/start""#).count == 2, "no turn of its own")
    }

    // MARK: - The thread's name

    /// Renamed in Luna, the thread is named in Codex (`thread/name/set`), so
    /// `codex resume` shows it: at once, by a short run that only names it
    /// when no turn is going, and again before the next turn.
    @Test func aRenameNamesTheThreadInCodex() async throws {
        let fake = try fake(turn: Self.replyAndFinish)
        let t = CodexAppServerTransport(cwd: fake.dir, executable: fake.executable)
        try await t.start()
        var reader = collect(t)
        try await t.send("one")
        _ = await reader.value
        let named = Task { () -> String? in
            for await e in t.events { if case .named(let n) = e { return n } }
            return nil
        }
        await t.setName("Timeout for paused hooks")
        try await eventually { fake.launches == 2 && fake.requests.contains(#""method":"thread/name/set""#) }
        let r = fake.requests
        #expect(r.contains(#""name":"Timeout for paused hooks""#) && r.contains(#""threadId":"t1""#))
        #expect(r.components(separatedBy: #""method":"turn/start""#).count == 2, "naming it starts no turn")
        #expect(await named.value == "Timeout for paused hooks", "Codex's word for it comes back")
        reader = collect(t)
        try await t.send("two")
        _ = await reader.value
        #expect(fake.requests.components(separatedBy: #""method":"thread/name/set""#).count == 3, "said again before the next turn")
        t.stop()
    }

    @Test func codexsNameUpdatesAreEvents() {
        let note = JSONRPC.decode(#"{"method":"thread/name/updated","params":{"threadId":"t1","threadName":"From Codex"}}"#)!
        #expect(CodexProtocol.events(note) == [.named("From Codex")])
    }
}
