import Foundation

// MARK: - ModBridge
// The protocol between Luna and the `luna` Claude Code mod (tools/plugins/luna).
// The mod runs inside Claude Code and speaks HTTP over `luna.sock`:
//
//   POST /v1/event                    a hook event, in the settings hooks' stdin shape
//   POST /v1/permission               held until the user clicks; the reply is
//                                     what the mod returns from classic.PermissionRequest
//   POST /v1/permission/cancel        the terminal answered that request first ({luna_request})
//   GET  /v1/sessions/{id}/commands   long-poll for what the notch asks the session to do
//   GET  /v1/tasks/{id}               the ticket a run was started for (x-luna-token)
//   POST /v1/tasks/{id}/comment       a harness's report on it: comment, status, check
//        /v1/tasks/{id}/status
//        /v1/tasks/{id}/check
//   POST /v1/tools/{name}             a session tool, with the session's capability (Labs: OutsideTools)
//
// docs/notch/MODS.md has the background and what the spike proved.

enum ModBridge {

    enum Route: Equatable, Sendable {
        case event
        case permission
        case cancelPermission
        case commands(sessionId: String)
        case task(id: String, action: TaskAction)
        case tool(String)
        case notFound
    }

    /// What a harness asks of its ticket. Never an approval, an answer, a
    /// start or a move: those stay with the user's clicks (docs/notch/HARNESS.md).
    enum TaskAction: String, Equatable, Sendable {
        case read, comment, status, check
    }

    static func route(method: String, path: String) -> Route {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        // ["", "v1", "tasks", id] or ["", "v1", "tasks", id, action]
        if parts.count >= 4, parts[1] == "v1", parts[2] == "tasks", !parts[3].isEmpty {
            let id = String(parts[3])
            switch (method, parts.count) {
            case ("GET", 4): return .task(id: id, action: .read)
            case ("POST", 5):
                guard let action = TaskAction(rawValue: String(parts[4])), action != .read else { return .notFound }
                return .task(id: id, action: action)
            default: return .notFound
            }
        }
        if method == "POST", parts.count == 4, parts[1] == "v1", parts[2] == "tools", !parts[3].isEmpty { return .tool(String(parts[3])) }
        switch (method, path) {
        case ("POST", "/v1/event"): return .event
        case ("POST", "/v1/permission"): return .permission
        case ("POST", "/v1/permission/cancel"): return .cancelPermission
        case ("GET", _):
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            // ["", "v1", "sessions", id, "commands"]
            guard parts.count == 5, parts[1] == "v1", parts[2] == "sessions",
                  parts[4] == "commands", !parts[3].isEmpty
            else { return .notFound }
            return .commands(sessionId: String(parts[3]))
        default: return .notFound
        }
    }

    /// The mod returns this object from `classic.PermissionRequest` as is, so it
    /// is the classic hook's `decision`, as a settings hook would print it
    /// inside `hookSpecificOutput`. Empty means no decision: the terminal asks.
    /// `message`: a deny's words for the agent, when the user wrote some.
    static func permissionReply(decision: String, payload: [String: Any], message: String? = nil) -> [String: Any] {
        switch decision {
        case "allow":
            return ["decision": ["behavior": "allow"]]
        case "always" where payload["agent"] as? String == CodexHooks.agent:
            // Codex's hook fails closed on `updatedPermissions`: allowed this once.
            return ["decision": ["behavior": "allow"]]
        case "always":
            // Claude Code persists the rule it suggested itself.
            let suggestions = payload["permission_suggestions"] as? [Any] ?? []
            return ["decision": ["behavior": "allow", "updatedPermissions": suggestions]]
        case "deny":
            let words = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ["decision": ["behavior": "deny", "message": words.isEmpty ? "Denied from Luna" : words]]
        default:
            return [:]
        }
    }

    /// An AskUserQuestion answered in the notch: the tool call goes ahead with
    /// its input rewritten to carry the answers.
    static func questionReply(toolInput: [String: Any], answers: [String: String]) -> [String: Any] {
        var updatedInput = toolInput
        var merged = updatedInput["answers"] as? [String: Any] ?? [:]
        for (question, answer) in answers { merged[question] = answer }
        updatedInput["answers"] = merged
        return ["decision": ["behavior": "allow", "updatedInput": updatedInput]]
    }

    /// What `/luna` asks Luna to do.
    enum Action: Equatable, Sendable {
        /// Start a Pomodoro focus session.
        case focusStart
        case focusStop
        /// Open this session in the notch.
        case show
    }

    static func action(from payload: [String: Any]) -> Action? {
        switch payload["action"] as? String {
        case "focus": .focusStart
        case "stop": .focusStop
        case "show": .show
        default: nil
        }
    }

    /// A JSON number as Int, whether it arrived integral or not.
    /// A harness's report, from its JSON: `{"body"}`, `{"state", "reason"?, "phase"?}`, `{"index", "done"}`.
    static func taskReport(_ action: TaskAction, payload: [String: Any]) -> RunController.Report? {
        switch action {
        case .read:
            return nil
        case .comment:
            guard let body = payload["body"] as? String else { return nil }
            return .comment(body)
        case .status:
            guard let raw = payload["state"] as? String, let state = RunState(rawValue: raw) else { return nil }
            return .status(state, reason: payload["reason"] as? String, phase: payload["phase"] as? String)
        case .check:
            guard let index = int(payload["index"]) else { return nil }
            return .check(index, done: payload["done"] as? Bool ?? true)
        }
    }

    static func int(_ value: Any?) -> Int? {
        (value as? NSNumber).map { Int($0.doubleValue.rounded()) }
    }

    static func context(from payload: [String: Any]) -> ContextUsage? {
        guard let c = payload["context"] as? [String: Any],
              let tokens = int(c["tokens"]), let window = int(c["window"]) else { return nil }
        let percent = int(c["percent"]) ?? (window > 0 ? tokens * 100 / window : 0)
        return ContextUsage(tokens: tokens, window: window, percent: percent)
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func rateLimits(from payload: [String: Any]) -> [RateLimitWindow]? {
        guard let list = payload["rateLimits"] as? [[String: Any]] else { return nil }
        return list.compactMap { w in
            guard let kind = w["kind"] as? String, let used = int(w["percentUsed"]) else { return nil }
            let resets = (w["resetsAt"] as? String).flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            return RateLimitWindow(kind: kind, percentUsed: used, resetsAt: resets)
        }
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - ModCommand

/// Something the notch asks a session to do, carried out by the mod.
struct ModCommand: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// `$.prompt.submit` — runs as a new turn once the session is idle.
        case submit
        /// `$.prompt.fill` — a draft in the prompt box.
        case fill
        /// `$.turn.abort` — stops the running turn.
        case abort
        /// `$.session.compact`
        case compact
    }

    var id: String = UUID().uuidString
    var kind: Kind
    var text: String? = nil

    static func submit(_ text: String) -> ModCommand { ModCommand(kind: .submit, text: text) }
    static func fill(_ text: String) -> ModCommand { ModCommand(kind: .fill, text: text) }
    static var abort: ModCommand { ModCommand(kind: .abort) }

    /// What the composer submits: the typed text, and a dropped file's path
    /// for Claude to read with its own tools.
    static func prompt(_ typed: String, attaching file: URL?) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let file else { return text }
        if text.isEmpty { return "Have a look at this file, shared from Luna: \(file.path)" }
        return "\(text)\n\nAttached from Luna: \(file.path)"
    }
    static var compact: ModCommand { ModCommand(kind: .compact) }
}

// MARK: - ModCommandQueue

/// Per-session commands waiting for the mod's next poll.
///
/// `take` blocks the calling thread — each socket client already has its own —
/// until a command arrives or the timeout passes. The poll doubles as the
/// session's heartbeat, which `lastPoll` exposes.
final class ModCommandQueue: @unchecked Sendable {
    /// A command no poll took in this long is dropped, not delivered late: a
    /// polling mod takes one within a second, and a session that stops
    /// polling for a minute is gone (`HookServer.heartbeatTimeout`).
    static let expiry: TimeInterval = 60

    private let condition = NSCondition()
    private var pending: [String: [(command: ModCommand, at: Date)]] = [:]
    private var polls: [String: Date] = [:]

    func enqueue(_ command: ModCommand, for sessionId: String, at now: Date = Date()) {
        condition.lock()
        pending[sessionId, default: []].append((command, now))
        condition.broadcast()
        condition.unlock()
    }

    func take(for sessionId: String, timeout: TimeInterval, now: () -> Date = Date.init) -> [ModCommand] {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        polls[sessionId] = Date()
        drop(olderThan: now(), for: sessionId)
        while pending[sessionId, default: []].isEmpty {
            if !condition.wait(until: deadline) { break }
        }
        polls[sessionId] = Date()
        drop(olderThan: now(), for: sessionId)
        return pending.removeValue(forKey: sessionId)?.map(\.command) ?? []
    }

    /// Under the lock.
    private func drop(olderThan now: Date, for sessionId: String) {
        guard let queued = pending[sessionId] else { return }
        let fresh = queued.filter { now.timeIntervalSince($0.at) <= Self.expiry }
        pending[sessionId] = fresh.isEmpty ? nil : fresh
    }

    func lastPoll(for sessionId: String) -> Date? {
        condition.lock()
        defer { condition.unlock() }
        return polls[sessionId]
    }

    func forget(_ sessionId: String) {
        condition.lock()
        pending.removeValue(forKey: sessionId)
        polls.removeValue(forKey: sessionId)
        condition.unlock()
    }
}
