import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// JSON-RPC 2.0, one message per line, as `codex app-server` speaks it.
struct JSONRPCTests {
    @Test func requestsAreOneLine() throws {
        let line = JSONRPC.request(id: 1, method: "initialize", params: ["clientInfo": ["name": "luna"]])
        #expect(!line.contains("\n"))
        let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        #expect(json?["id"] as? Int == 1 && json?["method"] as? String == "initialize" && json?["jsonrpc"] as? String == "2.0")
        #expect(((json?["params"] as? [String: Any])?["clientInfo"] as? [String: Any])?["name"] as? String == "luna")
    }

    @Test func repliesCarryTheRequestsId() throws {
        let json = try JSONSerialization.jsonObject(with: Data(JSONRPC.reply(id: 7, result: ["decision": "accept"]).utf8)) as? [String: Any]
        #expect(json?["id"] as? Int == 7)
        #expect((json?["result"] as? [String: Any])?["decision"] as? String == "accept")
    }

    @Test func incomingLinesAreSortedByShape() {
        // Codex's reply to initialize, verbatim: no jsonrpc field.
        let response = #"{"id":1,"result":{"userAgent":"luna/0.162.1","codexHome":"/Users/x/.codex"}}"#
        #expect(JSONRPC.decode(response) == .response(id: 1, result: ["userAgent": "luna/0.162.1", "codexHome": "/Users/x/.codex"], error: nil))
        let notification = #"{"method":"thread/status/changed","params":{"threadId":"t","status":"idle"}}"#
        #expect(JSONRPC.decode(notification) == .notification(method: "thread/status/changed", params: ["threadId": "t", "status": "idle"]))
        let request = #"{"id":3,"method":"item/commandExecution/requestApproval","params":{"threadId":"t","command":"ls"}}"#
        #expect(JSONRPC.decode(request) == .request(id: 3, method: "item/commandExecution/requestApproval", params: ["threadId": "t", "command": "ls"]))
        #expect(JSONRPC.decode(#"{"id":2,"error":{"code":-32600,"message":"not logged in"}}"#) == .response(id: 2, result: nil, error: "not logged in"))
        #expect(JSONRPC.decode("nope") == nil)
    }

    /// `JSONSerialization`'s objects become values: numbers stay numbers, booleans booleans.
    @Test func foundationObjectsBecomeValues() {
        let wrapped = JSONValue.wrap(["n": 3, "f": 1.5, "b": true, "s": "x", "a": [1, "y"], "o": ["k": false], "z": NSNull()])
        #expect(wrapped["n"]?.int == 3 && wrapped["f"]?.double == 1.5)
        #expect(wrapped["b"]?.bool == true && wrapped["b"]?.int == nil)
        #expect(wrapped["s"]?.string == "x")
        #expect(wrapped["a"]?.array?.count == 2 && wrapped["a"]?.array?.first?.int == 1)
        #expect(wrapped["o"]?["k"]?.bool == false)
        #expect(wrapped["z"] == .null)
    }
}
