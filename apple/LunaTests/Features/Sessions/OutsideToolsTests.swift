import Darwin
import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime

/// The session tools for a Claude Code session outside Luna: its socket is the user's alone, and no session speaks as another.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct OutsideToolsTests {
    private let rig = SessionToolRig()
    private final class Alive { var dead: Set<pid_t> = [] }
    private let alive = Alive()

    private func tools(ours: Set<String> = []) -> OutsideTools {
        OutsideTools(desk: { [rig] in rig.desk }, proposals: rig.proposals, isOurs: { ours.contains($0) }, isAlive: { [alive] in !alive.dead.contains($0) },
                     folder: { $0 == 900 ? nil : "/work/real-\($0)" })
    }
    private func start(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["hook_event_name": "SessionStart", "session_id": id, "cwd": "/work/demo"].merging(more) { $1 }
    }
    private func claude(_ pid: pid_t?) -> OutsideTools.Peer? { pid.map { .init(pid: $0, isClaude: true) } }
    private func capability(_ answer: [String: Any]) -> String? { (answer["tools"] as? [String: Any])?["capability"] as? String }

    // MARK: The socket

    /// Its mode, and this user's own peer. Another user's process can't be made here: that one is refused is `isUsers`'s
    /// one comparison, of a peer that can't be told (below), and the mode's that it can't connect at all.
    @Test func theSocketIsTheUsersAlone() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "l\(UInt32.random(in: 0...UInt32.max)).sock").path
        defer { unlink(path) }
        let fd = try #require(UnixSocket.listen(at: path))
        defer { close(fd) }
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        #expect(mode & 0o777 == 0o600, "nobody else's process connects")
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(client) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
        let joined = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(joined == 0)
        let peer = accept(fd, nil, nil)
        defer { close(peer) }
        #expect(UnixSocket.isUsers(peer) && UnixSocket.pid(peer) == getpid() && !UnixSocket.isClaudeCode(peer))
        #expect(!UnixSocket.isUsers(-1) && UnixSocket.pid(-1) == nil, "one that can't be told is refused")
    }

    @Test func theRouteIsAPostWithOneName() {
        #expect(ModBridge.route(method: "POST", path: "/v1/tools/ticket_list") == .tool("ticket_list"))
        for (method, path) in [("GET", "/v1/tools/ticket_list"), ("POST", "/v1/tools/"), ("POST", "/v1/tools/a/b"), ("POST", "/v1/tools")] {
            #expect(ModBridge.route(method: method, path: path) == .notFound, "\(method) \(path)")
        }
        #expect(!OutsideTools.isOffered, "off, the socket answers it 404, as before")
    }

    // MARK: The capability

    @Test func aSessionIsGivenOneCapabilityAndOnlyItsProcessHearsItAgain() throws {
        let t = tools()
        let first = try #require(capability(t.greet(start("sess-0001"), peer: claude(100))))
        #expect(first.count == 64)
        #expect(capability(t.greet(start("sess-0001"), peer: claude(100))) == first, "a hello of the same process")
        #expect(t.greet(start("sess-0001"), peer: claude(200)).isEmpty, "another process learns nothing of it")
        #expect(t.greet(start("sess-0002"), peer: claude(nil)).isEmpty, "a peer that can't be told has none")
        #expect(capability(t.greet(start("sess-0002"), peer: claude(200))) != first)
        #expect(t.greet(start("x"), peer: claude(300)).isEmpty && t.greet(["session_id": 3], peer: claude(300)).isEmpty)
        #expect(t.greet(start("sess-0003", ["agent": "codex-terminal"]), peer: claude(300)).isEmpty, "Claude Code's mod alone")
        #expect(tools(ours: ["sess-0009"]).greet(start("sess-0009"), peer: claude(300)).isEmpty, "a session Luna runs has Luna's own")
        alive.dead = [100]
        #expect(capability(t.greet(start("sess-0001"), peer: claude(400))) != first, "its process is gone: another is another")
    }

    /// Any process of the user's can post a start with any id and folder: only Claude Code's own, as Apple signs it, is
    /// given anything, and what it says of its folder isn't what the card says.
    @Test func onlyClaudeCodesOwnProcessIsGivenOne() throws {
        let t = tools()
        #expect(t.greet(start("sess-0001"), peer: .init(pid: 100, isClaude: false)).isEmpty, "a script's made-up session")
        #expect(t.greet(start("sess-0001"), peer: nil).isEmpty)
        #expect(t.greet(start("sess-0001"), peer: claude(900)).isEmpty, "its folder can't be told")
        #expect(!UnixSocket.isClaudeCode(pid: getpid()) && !UnixSocket.isClaudeCode(pid: 1) && !UnixSocket.isClaudeCode(-1), "read off the process's signature")
    }

    /// Nobody else ends it: not a SessionEnd of another process, nor Luna's own forgetting of a name.
    @Test func onlyItsProcessEndsIt() async throws {
        try await rig.live()
        let t = tools()
        let a = try #require(capability(t.greet(start("sess-0001"), peer: claude(100))))
        let call = Task { await t.call("ticket_propose", session: "sess-0001", capability: a, pid: 100, json: #"{"tickets":[{"title":"A"}]}"#) }
        await soon { !rig.proposals.waiting.isEmpty }
        t.end("sess-0001", pid: 200)
        t.end("sess-0001", pid: nil)
        #expect(rig.proposals.waiting.count == 1)
        alive.dead = [100]
        t.prune()
        #expect(rig.proposals.waiting.isEmpty, "its process is gone, and so is it")
        #expect(await call.value.1.contains("Nothing was sent"))
    }

    /// However many sessions ask, so many cards from outside are open at once.
    @Test func cardsFromOutsideAreFewInAll() async throws {
        try await rig.live()
        let t = tools()
        var calls: [Task<(Int, String), Never>] = []
        for n in 0..<3 {
            let key = try #require(capability(t.greet(start("sess-000\(n)"), peer: claude(pid_t(100 + n)))))
            for i in 0..<3 {
                calls.append(Task { await t.call("ticket_propose", session: "sess-000\(n)", capability: key, pid: pid_t(100 + n), json: "{\"tickets\":[{\"title\":\"T\(n)\(i)\"}]}") })
                await soon { rig.proposals.waiting.count == min(calls.count, ProposalBook.outsideAtMost) }
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.proposals.waiting.count == ProposalBook.outsideAtMost && ProposalBook.outsideAtMost < 9)
        let own = Task { [rig] in await rig.call("ticket_propose", #"{"tickets":[{"title":"Mine"}]}"#) }
        await soon { rig.proposals.waiting.count == ProposalBook.outsideAtMost + 1 }
        #expect(rig.proposals.waiting.count == ProposalBook.outsideAtMost + 1, "a session of Luna's has its own place")
        for n in 0..<3 { t.end("sess-000\(n)", pid: pid_t(100 + n)) }
        rig.proposals.closed(session: rig.session)
        for call in calls { _ = await call.value }
        _ = await own.value
    }

    @Test func theyReadAndProposeAndHoldNoTicket() {
        let names = Set(OutsideTools.tools.compactMap { $0["name"] as? String })
        #expect(names == OutsideTools.names && names.isSubset(of: SessionToolList.names))
        for own in SessionToolList.own.union(["plan_write", "plan_read", "ticket_start_work", "ticket_handoff"]) { #expect(!names.contains(own), "\(own)") }
    }

    @Test func aCallNeedsItsSessionsCapability() async throws {
        try await rig.live()
        let t = tools()
        let a = try #require(capability(t.greet(start("sess-0001"), peer: claude(100)))), b = try #require(capability(t.greet(start("sess-0002"), peer: claude(200))))
        let good = await t.call("ticket_list", session: "sess-0001", capability: a, pid: 100, json: "{}")
        #expect(good.0 == 200 && good.1.contains("LUNA-14"))
        for (session, capability) in [("sess-0001", b), ("sess-0001", ""), ("nobody", a), ("", "")] {
            #expect(await t.call("ticket_list", session: session, capability: capability, pid: 100, json: "{}").0 == 403)
        }
        #expect(await t.call("ticket_list", session: "sess-0001", capability: a, pid: 300, json: "{}").0 == 403, "the capability, from another process")
        for name in ["task_comment", "ticket_handoff", "ticket_start_work", "plan_write", "decide"] {
            #expect(await t.call(name, session: "sess-0001", capability: a, pid: 100, json: "{}").0 == 404, "\(name)")
        }
        t.end("sess-0001", pid: 100)
        #expect(await t.call("ticket_list", session: "sess-0001", capability: a, pid: 100, json: "{}").0 == 403, "ended, it opens nothing")
    }

    @Test func itsCardsAreItsOwnAndGoWithIt() async throws {
        try await rig.live()
        let t = tools()
        let a = try #require(capability(t.greet(start("sess-0001"), peer: claude(100)))), b = try #require(capability(t.greet(start("sess-0002"), peer: claude(200))))
        let call = Task { await t.call("ticket_propose", session: "sess-0001", capability: a, pid: 100, json: #"{"tickets":[{"title":"A"}]}"#) }
        await soon { !rig.proposals.waiting.isEmpty }
        let card = try #require(rig.proposals.waiting.first)
        #expect(card.who == "Claude Code in real-100" && card.unverified && t.session(of: "sess-0001") == card.session && t.agentSession(of: card.session) == "sess-0001")
        let stolen = await t.call("ticket_propose", session: "sess-0002", capability: b, pid: 200, json: #"{"replaces":"\#(card.id.uuidString)","tickets":[{"title":"B"}]}"#)
        #expect(stolen.1.contains("No proposal of yours"))
        #expect(await t.call("proposal_status", session: "sess-0002", capability: b, pid: 200, json: "{}").1.contains("No proposal of yours"))
        t.end("sess-0001", pid: 100)
        #expect(await call.value.1.contains("Nothing was sent") && rig.proposals.waiting.isEmpty)
        #expect(rig.board.machine.count("POST /tasks/batch") == 0)
    }

    @Test func turnedOffEveryCapabilityIsGone() async throws {
        let flags = FeatureFlags(defaults: nil)
        for flag in [FeatureFlag.sessionsPro] { flags.set(flag, on: true) }
        let t = tools()
        t.follow(flags)
        #expect(OutsideTools.isOffered)
        let a = try #require(capability(t.greet(start("sess-0001"), peer: claude(100))))
        flags.set(.sessionsPro, on: false)
        #expect(!OutsideTools.isOffered)
        #expect(await t.call("ticket_list", session: "sess-0001", capability: a, pid: 100, json: "{}").0 == 403)
    }
}
