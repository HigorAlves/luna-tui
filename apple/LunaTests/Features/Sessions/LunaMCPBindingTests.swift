import Darwin
import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A run's MCP server answers the process it was started for: its token is in no argv, and is no use to another.
@Suite(.timeLimit(.minutes(1)), .serialized, .tags(.process))
struct LunaMCPBindingTests {
    private func host(bound: Bool = true) async throws -> LunaMCPHost {
        let host = LunaMCPHost(hasTicket: false, bound: bound, sessionTools: { false }, machineTools: { false }, call: { _, _ in .init(text: "ok") })
        try await host.start()
        return host
    }

    /// `/bin/sh` running curl against the server `times`, each answer's status on a line; its own group as an agent's.
    private func curl(_ host: LunaMCPHost, times: Int = 1, wait: String = "0") throws -> (Process, Pipe) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        let one = "curl -s -o /dev/null -w '%{http_code}\\n' -H 'Authorization: Bearer \(host.token)' -H 'content-type: application/json' -d '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}' \(host.url)"
        p.arguments = ["-c", "sleep \(wait); " + Array(repeating: one, count: times).joined(separator: "; ")]
        p.standardOutput = out
        try p.run()
        return (p, out)
    }
    private func said(_ out: Pipe) -> [String] {
        String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
    }

    @Test func anotherProcessWithTheTokenIsRefused() async throws {
        let h = try await host()
        defer { h.stop() }
        let (mine, out) = try curl(h, wait: "0.3")
        h.bind(child: mine.processIdentifier)
        let (other, theirs) = try curl(h)
        #expect(said(theirs) == ["401"], "the token is right, the process isn't")
        #expect(said(out) == ["200"], "its own child, through a shell as some installs start it")
        mine.waitUntilExit(); other.waitUntilExit()
    }

    /// The first of its processes to speak is the one: what that process runs later (an agent's own curl) is another.
    @Test func whatTheAgentRunsIsAnother() async throws {
        let h = try await host()
        defer { h.stop() }
        let (mine, out) = try curl(h, times: 2, wait: "0.2")
        h.bind(child: mine.processIdentifier)
        #expect(said(out) == ["200", "401"], "two curls of one shell are two processes")
        mine.waitUntilExit()
    }

    @Test func beforeItsProcessIsKnownNothingIsAnswered() async throws {
        let h = try await host()
        defer { h.stop() }
        let (other, theirs) = try curl(h)
        #expect(said(theirs) == ["401"])
        other.waitUntilExit()
        let free = try await host(bound: false)
        defer { free.stop() }
        let (any, out) = try curl(free)
        #expect(said(out) == ["200"], "one that isn't bound asks for its token alone")
        any.waitUntilExit()
    }

    /// A proxy set for the user's shell is never in the way of Luna's own server, nor sees its token.
    @Test func loopbackGoesThroughNoProxy() {
        let claude = ClaudeCodeTransport.childEnvironment(path: nil, extra: ["NO_PROXY": "internal.acme"], billing: .subscription, secret: nil)
        let codex = CodexAppServerTransport.command(direct: true, path: nil, extra: [:], billing: .subscription, secret: nil).environment
        for env in [claude, codex] {
            for key in ["NO_PROXY", "no_proxy"] { #expect(env[key]?.split(separator: ",").contains("127.0.0.1") == true, "\(key)") }
        }
        #expect(claude["NO_PROXY"]?.hasPrefix("internal.acme,") == true, "the user's own stay")
        #expect(LunaMCPHost.noProxy(["no_proxy": "a, 127.0.0.1"], base: [:])["no_proxy"] == "a, 127.0.0.1" && LunaMCPHost.noProxy([:], base: ["NO_PROXY": "b"])["NO_PROXY"] == "b,127.0.0.1", "once, and what it would inherit stays")
        #expect(LunaMCPHost.noProxy([:], base: ["NO_PROXY": "*"])["NO_PROXY"] == "*")
    }

    @Test func theConfigIsAFileOfTheUsersGoneOnceRead() async throws {
        let h = try await host(bound: false)
        let file = try h.configFile()
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
        #expect(mode & 0o777 == 0o600)
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("Bearer \(h.token)") && !file.path.contains(h.token))
        let (p, out) = try curl(h)
        #expect(said(out) == ["200"])
        p.waitUntilExit()
        #expect(!FileManager.default.fileExists(atPath: file.path), "its process has it: the file goes")
        let spare = try await host(), spareFile = try spare.configFile()
        spare.stop()
        #expect(!FileManager.default.fileExists(atPath: spareFile.path), "one nobody came for goes with its server")
    }
}
