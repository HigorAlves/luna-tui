import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Luna's MCP server for one run: loopback only, its own token, the ticket
/// tools and `notify`, each call handed to Luna's own handlers.
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct LunaMCPHostTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(String, [String: Any])] = []
        var all: [(String, [String: Any])] { lock.withLock { seen } }
        func add(_ name: String, _ json: String) {
            let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            lock.withLock { seen.append((name, args)) }
        }
    }

    private func host(ticket: Bool = true, calls: Calls = Calls()) async throws -> LunaMCPHost {
        let host = LunaMCPHost(hasTicket: ticket, sessionTools: { false }, machineTools: { false }) { name, args in
            calls.add(name, args)
            return name == "task_comment" ? .init(text: "Posted on the ticket.") : .init(text: "nope", isError: true)
        }
        try await host.start()
        return host
    }

    private func post(_ host: LunaMCPHost, _ body: [String: Any], token: String? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(host.port)/mcp")))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token ?? host.token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    private func rpc(_ method: String, id: Int = 1, _ params: [String: Any] = [:]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    @Test func itAnswersInitializeAsAToolServer() async throws {
        let h = try await host()
        defer { h.stop() }
        let (status, json) = try await post(h, rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                                                   "clientInfo": ["name": "claude-code", "version": "2.1.308"]]))
        let result = json["result"] as? [String: Any]
        #expect(status == 200)
        #expect(result?["protocolVersion"] as? String == "2025-06-18")
        #expect((result?["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect((result?["serverInfo"] as? [String: Any])?["name"] as? String == "luna")
        let (accepted, _) = try await post(h, ["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(accepted == 202, "a notification has no reply")
    }

    @Test func aTicketsRunListsTheTicketToolsAndNotify() async throws {
        let h = try await host()
        defer { h.stop() }
        let tools = (try await post(h, rpc("tools/list")).1["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        #expect(Set(tools?.compactMap { $0["name"] as? String } ?? []) == ["task_read", "task_comment", "task_status", "task_check", "notify"])
        #expect(tools?.allSatisfy { $0["inputSchema"] is [String: Any] } == true)
        let plain = try await host(ticket: false)
        defer { plain.stop() }
        let only = (try await post(plain, rpc("tools/list")).1["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        #expect(only?.compactMap { $0["name"] as? String } == ["notify"], "no ticket, no ticket tools")
    }

    @Test func aCallGoesToLunasHandler() async throws {
        let calls = Calls()
        let h = try await host(calls: calls)
        defer { h.stop() }
        let (_, ok) = try await post(h, rpc("tools/call", ["name": "task_comment", "arguments": ["body": "Plan done."]]))
        let result = ok["result"] as? [String: Any]
        #expect((result?["content"] as? [[String: Any]])?.first?["text"] as? String == "Posted on the ticket.")
        #expect(result?["isError"] as? Bool == false)
        #expect(calls.all.first?.0 == "task_comment" && calls.all.first?.1["body"] as? String == "Plan done.")
        let (_, failed) = try await post(h, rpc("tools/call", id: 2, ["name": "task_status", "arguments": ["state": "x"]]))
        #expect((failed["result"] as? [String: Any])?["isError"] as? Bool == true)
    }

    @Test func aWrongTokenIsRefused() async throws {
        let h = try await host()
        defer { h.stop() }
        let (status, _) = try await post(h, rpc("tools/list"), token: "not-it")
        #expect(status == 401)
    }

    @Test func anUnknownMethodIsAnRPCError() async throws {
        let h = try await host()
        defer { h.stop() }
        let (_, json) = try await post(h, rpc("resources/list"))
        #expect((json["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test func itListensOnLoopbackOnlyWithAFreshToken() async throws {
        let a = try await host(), b = try await host()
        defer { a.stop(); b.stop() }
        #expect(a.token != b.token && a.token.count >= 43, "32 random bytes, base64url")
        #expect(a.port != 0 && a.port != b.port)
        let config = try #require((try? JSONSerialization.jsonObject(with: Data(a.claudeConfig.utf8))) as? [String: Any])
        let luna = (config["mcpServers"] as? [String: Any])?["luna"] as? [String: Any]
        #expect(luna?["type"] as? String == "http")
        #expect(luna?["url"] as? String == "http://127.0.0.1:\(a.port)/mcp")
        #expect((luna?["headers"] as? [String: String])?["Authorization"] == "Bearer \(a.token)")
    }

    @Test func stoppedItAnswersNothing() async throws {
        let h = try await host()
        h.stop()
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: (any Error).self) { _ = try await post(h, rpc("tools/list")) }
    }

    // MARK: - Hardening (security review, 2026-10-29)

    private func parse(_ text: String, token: String = "tok") -> LunaMCPHost.Parsed {
        LunaMCPHost.parse(Data(text.utf8), token: token)
    }

    @Test func aNegativeLengthIsRefusedNotTrusted() {
        #expect(parse("POST /mcp HTTP/1.1\r\nAuthorization: Bearer tok\r\nContent-Length: -1\r\n\r\n") == .bad)
        #expect(parse("POST /mcp HTTP/1.1\r\nAuthorization: Bearer tok\r\nContent-Length: abc\r\n\r\n") == .bad)
    }

    @Test func theTokenIsCheckedBeforeTheBodyArrives() {
        #expect(parse("POST /mcp HTTP/1.1\r\nAuthorization: Bearer nope\r\nContent-Length: 1000000\r\n\r\n") == .unauthorized)
        #expect(parse("POST /mcp HTTP/1.1\r\nAuthorization: Bearer tok\r\nContent-Length: 10\r\n\r\n{}") == .incomplete)
    }

    @Test func headersHaveACeiling() {
        let long = "POST /mcp HTTP/1.1\r\nX: " + String(repeating: "a", count: LunaMCPHost.headerLimit + 1)
        #expect(parse(long) == .bad, "no end of headers in sight: refused, not buffered")
        #expect(parse("POST /mcp HTTP/1.1\r\nX: a") == .incomplete)
    }

    @Test func aWholeRequestParses() {
        guard case .request(let r) = parse("POST /mcp HTTP/1.1\r\nAuthorization: Bearer tok\r\nContent-Length: 2\r\n\r\n{}") else {
            Issue.record("not parsed"); return
        }
        #expect(r.method == "POST" && r.path == "/mcp" && r.body == Data("{}".utf8))
    }

    @Test func onlySoManyConnectionsAtOnce() {
        #expect(LunaMCPHost.connectionLimit <= 8 && LunaMCPHost.requestDeadline <= .seconds(10))
    }
}
