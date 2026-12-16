import Foundation
import LunaCore

/// An MCP server asking the user for input, mid-turn: Claude's control
/// request `elicitation` (2.1.308) and Codex's `mcpServer/elicitation/request`
/// (0.164.0) carry the same thing, so one form shows both. The fields come
/// from the server's schema; nothing goes back until the form holds; each
/// agent hears the answer in its own words. Luna's own server never asks.
struct McpForm: Identifiable, Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let value: String
        let title: String
    }

    enum Kind: Equatable, Sendable {
        case text(format: String?, minLength: Int?, maxLength: Int?)
        case number(integer: Bool, min: Double?, max: Double?)
        case boolean
        case choice(options: [Option], multi: Bool)
    }

    struct Field: Identifiable, Equatable, Sendable {
        let key: String
        let title: String
        let detail: String?
        let kind: Kind
        let required: Bool
        let defaultValue: Value?
        /// Masked, never logged, gone once answered.
        let secret: Bool
        var id: String { key }
    }

    enum Value: Equatable, Sendable {
        case text(String)
        case number(Double)
        case flag(Bool)
        case picks([String])
    }

    enum Answer: Sendable {
        case accept([String: any Sendable])
        case decline, cancel
    }

    /// The agent's request id: Claude's string, Codex's number as text.
    let id: String
    let server: String
    let message: String
    let title: String?
    /// URL mode: the user goes there; the form has no fields.
    let url: URL?
    let fields: [Field]

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.server == b.server && a.message == b.message }

    // MARK: - Reading the requests

    static func claude(requestId: String, _ request: [String: Any]) -> McpForm? {
        guard let server = request["mcp_server_name"] as? String else { return nil }
        return McpForm(id: requestId, server: request["display_name"] as? String ?? server,
                       message: request["message"] as? String ?? "", title: request["title"] as? String,
                       url: (request["mode"] as? String == "url") ? (request["url"] as? String).flatMap(URL.init(string:)) : nil,
                       fields: fields(request["requested_schema"] as? [String: Any] ?? [:], order: request["property_order"] as? [String]))
    }

    static func codex(requestId: Int, _ p: [String: JSONValue]) -> McpForm? {
        guard let server = p["serverName"]?.string else { return nil }
        let schema = p["requestedSchema"].map(JSONValue.any) as? [String: Any] ?? [:]
        return McpForm(id: String(requestId), server: server, message: p["message"]?.string ?? "", title: nil,
                       url: p["mode"]?.string == "url" ? p["url"]?.string.flatMap(URL.init(string:)) : nil,
                       fields: fields(schema, order: nil))
    }

    /// The schema's top-level properties as fields, in the server's order
    /// when it says one (Claude's `property_order`), else by key.
    static func fields(_ schema: [String: Any], order: [String]?) -> [Field] {
        let props = schema["properties"] as? [String: [String: Any]] ?? [:]
        let required = Set(schema["required"] as? [String] ?? [])
        let keys = (order ?? []).filter { props[$0] != nil } + props.keys.filter { !(order ?? []).contains($0) }.sorted()
        return keys.compactMap { key in
            guard let p = props[key], let kind = kind(p) else { return nil }
            let format = p["format"] as? String
            let secret = format == "password" || key.lowercased().contains("password") || key.lowercased().contains("secret")
                || key.lowercased().contains("token") || key.lowercased().replacingOccurrences(of: "_", with: "").contains("apikey")
            return Field(key: key, title: p["title"] as? String ?? key, detail: p["description"] as? String, kind: kind,
                         required: required.contains(key), defaultValue: defaultValue(p["default"], kind), secret: secret)
        }
    }

    private static func kind(_ p: [String: Any]) -> Kind? {
        if let options = options(p) { return .choice(options: options, multi: false) }
        switch p["type"] as? String {
        case "string":
            return .text(format: p["format"] as? String, minLength: (p["minLength"] as? NSNumber)?.intValue,
                         maxLength: (p["maxLength"] as? NSNumber)?.intValue)
        case "number", "integer":
            return .number(integer: p["type"] as? String == "integer", min: (p["minimum"] as? NSNumber)?.doubleValue,
                           max: (p["maximum"] as? NSNumber)?.doubleValue)
        case "boolean":
            return .boolean
        case "array":
            guard let items = p["items"] as? [String: Any], let options = options(items) else { return nil }
            return .choice(options: options, multi: true)
        default:
            return nil
        }
    }

    /// `enum` (+ `enumNames`), or `oneOf`/`anyOf` of `{const, title}`.
    private static func options(_ p: [String: Any]) -> [Option]? {
        if let values = p["enum"] as? [String] {
            let names = p["enumNames"] as? [String]
            return values.enumerated().map { Option(value: $1, title: names?.indices.contains($0) == true ? names![$0] : $1) }
        }
        if let list = (p["oneOf"] ?? p["anyOf"]) as? [[String: Any]] {
            let options = list.compactMap { o in (o["const"] as? String).map { Option(value: $0, title: o["title"] as? String ?? $0) } }
            return options.isEmpty ? nil : options
        }
        return nil
    }

    private static func defaultValue(_ value: Any?, _ kind: Kind) -> Value? {
        switch (kind, value) {
        case (.text, let s as String): .text(s)
        case (.choice(_, false), let s as String): .text(s)
        case (.choice(_, true), let a as [String]): .picks(a)
        case (.boolean, let b as Bool): .flag(b)
        case (.number, let n as NSNumber): .number(n.doubleValue)
        default: nil
        }
    }

    // MARK: - The answer

    var defaults: [String: Value] {
        Dictionary(uniqueKeysWithValues: fields.compactMap { f in f.defaultValue.map { (f.key, $0) } })
    }

    /// What is wrong with the values, by field; empty when the form holds.
    func problems(_ values: [String: Value]) -> [String: String] {
        var out: [String: String] = [:]
        for f in fields {
            let v = values[f.key]
            let empty: Bool = switch v {
            case nil: true
            case .text(let s)?: s.trimmingCharacters(in: .whitespaces).isEmpty
            case .picks(let a)?: a.isEmpty
            default: false
            }
            if empty { if f.required { out[f.key] = "Required." }; continue }
            switch (f.kind, v) {
            case (.text(_, let min, let max), .text(let s)?):
                if let min, s.count < min { out[f.key] = "At least \(min) characters." }
                if let max, s.count > max { out[f.key] = "At most \(max) characters." }
            case (.number(let integer, let min, let max), .number(let n)?):
                if integer, n.rounded() != n { out[f.key] = "A whole number." }
                if let min, n < min { out[f.key] = "At least \(Self.number(min))." }
                if let max, n > max { out[f.key] = "At most \(Self.number(max))." }
            case (.choice(let options, false), .text(let s)?):
                if !options.contains(where: { $0.value == s }) { out[f.key] = "Pick one." }
            default:
                break
            }
        }
        return out
    }

    /// The values as the server's schema takes them.
    func content(_ values: [String: Value]) -> [String: any Sendable] {
        var out: [String: any Sendable] = [:]
        for f in fields {
            guard let v = values[f.key] else { continue }
            switch (f.kind, v) {
            case (.number(true, _, _), .number(let n)): out[f.key] = Int(n)
            case (_, .number(let n)): out[f.key] = n
            case (_, .text(let s)) where !s.isEmpty: out[f.key] = s
            case (_, .flag(let b)): out[f.key] = b
            case (_, .picks(let a)): out[f.key] = a
            default: break
            }
        }
        return out
    }

    private static func number(_ n: Double) -> String { n.rounded() == n ? String(Int(n)) : String(n) }

    // MARK: - In the notch

    /// The form as the notch's question card asks it, one question a field,
    /// when the card can carry it: no secret, no link, four fields at most.
    var notchQuestions: [[String: Any]]? {
        guard url == nil, !fields.isEmpty, fields.count <= 4, !fields.contains(where: \.secret) else { return nil }
        return fields.map { f in
            let options: [[String: Any]] = switch f.kind {
            case .choice(let options, _): options.map { ["label": $0.title] }
            case .boolean: [["label": "Yes"], ["label": "No"]]
            default: []
            }
            var multi = false
            if case .choice(_, true) = f.kind { multi = true }
            return ["question": f.title, "header": server, "options": options, "multiSelect": multi]
        }
    }

    /// The card's answers (by question, a field's title) as the form's values.
    func values(fromAnswers answers: [String: Any]) -> [String: Value] {
        var out: [String: Value] = [:]
        for f in fields {
            guard let answer = (answers[f.title] as? String)?.trimmingCharacters(in: .whitespaces), !answer.isEmpty else { continue }
            switch f.kind {
            case .text: out[f.key] = .text(answer)
            case .number: if let n = Double(answer) { out[f.key] = .number(n) }
            case .boolean: out[f.key] = .flag(answer.lowercased() == "yes" || answer.lowercased() == "true")
            case .choice(let options, false):
                out[f.key] = .text(options.first { $0.title == answer || $0.value == answer }?.value ?? answer)
            case .choice(let options, true):
                let picked = answer.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                out[f.key] = .picks(picked.map { p in options.first { $0.title == p || $0.value == p }?.value ?? p })
            }
        }
        return out
    }

    // MARK: - Each agent's words

    static func claudeReply(requestId: String, _ answer: Answer) -> ClaudeWrite {
        var body: [String: Any] = ["action": action(answer)]
        if case .accept(let content) = answer { body["content"] = content }
        return ClaudeWrite(json: ["type": "control_response", "response": ["subtype": "success", "request_id": requestId, "response": body]])
    }

    static func codexReply(requestId: Int, _ answer: Answer) -> String {
        var result: [String: Any] = ["action": action(answer), "_meta": NSNull()]
        if case .accept(let content) = answer { result["content"] = content } else { result["content"] = NSNull() }
        return JSONRPC.reply(id: requestId, result: result)
    }

    private static func action(_ answer: Answer) -> String {
        switch answer {
        case .accept: "accept"
        case .decline: "decline"
        case .cancel: "cancel"
        }
    }
}

extension JSONValue {
    /// As `JSONSerialization` would hand it.
    static func any(_ value: JSONValue) -> Any {
        switch value {
        case .null: NSNull()
        case .bool(let b): b
        case .number(let n): n
        case .string(let s): s
        case .array(let a): a.map(any)
        case .object(let o): o.mapValues(any)
        }
    }
}
