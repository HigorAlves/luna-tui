import Foundation
import LunaCore

/// JSON-RPC 2.0, one message per line, as `codex app-server` speaks it on
/// stdio. Codex's own replies leave the `jsonrpc` field out.
enum JSONRPC {
    enum Incoming: Equatable {
        case response(id: Int, result: [String: JSONValue]?, error: String?)
        case notification(method: String, params: [String: JSONValue])
        case request(id: Int, method: String, params: [String: JSONValue])
    }

    static func request(id: Int, method: String, params: [String: Any]) -> String {
        line(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    static func notification(method: String, params: [String: Any] = [:]) -> String {
        line(["jsonrpc": "2.0", "method": method, "params": params])
    }

    static func reply(id: Int, result: [String: Any]) -> String {
        line(["jsonrpc": "2.0", "id": id, "result": result])
    }

    static func error(id: Int, code: Int, message: String) -> String {
        line(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    /// One line, slashes unescaped (`thread/start`, not `thread\/start`) and
    /// keys sorted, so a line reads the same way every time.
    static func line(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ line: String) -> Incoming? {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        let id = json["id"] as? Int
        let method = json["method"] as? String
        let params = (json["params"] as? [String: Any]).map(JSONValue.wrap) ?? [:]
        switch (id, method) {
        case let (id?, method?): return .request(id: id, method: method, params: params)
        case let (nil, method?): return .notification(method: method, params: params)
        case let (id?, nil):
            let error = (json["error"] as? [String: Any])?["message"] as? String
            return .response(id: id, result: (json["result"] as? [String: Any]).map(JSONValue.wrap), error: error)
        default: return nil
        }
    }
}
